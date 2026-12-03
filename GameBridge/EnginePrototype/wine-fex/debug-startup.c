/* Bounded debugger for one task-owned x64 Windows startup process.
 * Usage: debug-startup.exe TARGET_WINDOWS_PATH [unchanged target arguments...]
 * Logs numeric exception/context/image-stack data only; never modifies the target.
 */
#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0600
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <wchar.h>

#define OBSERVATION_MS 30000u
#define CLEANUP_MS 5000u
#define COMMAND_CAPACITY 32768u
#define STACK_WORDS 128u
#define DIAGNOSTIC_STOP_CODE 0xe0000001u

static volatile LONG interrupted;

static BOOL WINAPI on_control(DWORD control)
{
    if (control == CTRL_C_EVENT || control == CTRL_BREAK_EVENT ||
        control == CTRL_CLOSE_EVENT || control == CTRL_LOGOFF_EVENT ||
        control == CTRL_SHUTDOWN_EVENT) {
        InterlockedExchange(&interrupted, 1);
        return TRUE;
    }
    return FALSE;
}

static BOOL append_char(wchar_t *command, size_t *length, wchar_t ch)
{
    if (*length + 1 >= COMMAND_CAPACITY) return FALSE;
    command[(*length)++] = ch;
    command[*length] = 0;
    return TRUE;
}

/* Requote argv according to the Windows CRT rules, preserving every argument. */
static BOOL append_argument(wchar_t *command, size_t *length, const wchar_t *argument)
{
    const wchar_t *cursor = argument;
    if (*length && !append_char(command, length, L' ')) return FALSE;
    if (!append_char(command, length, L'"')) return FALSE;
    for (;;) {
        size_t slashes = 0;
        while (*cursor == L'\\') { slashes++; cursor++; }
        if (*cursor == L'"' || !*cursor) {
            size_t count = slashes * 2 + (*cursor == L'"' ? 1 : 0);
            while (count--) if (!append_char(command, length, L'\\')) return FALSE;
        } else {
            while (slashes--) if (!append_char(command, length, L'\\')) return FALSE;
        }
        if (!*cursor) break;
        if (!append_char(command, length, *cursor++)) return FALSE;
    }
    return append_char(command, length, L'"');
}

static BOOL read_exact(HANDLE process, uint64_t address, void *output, SIZE_T size)
{
    SIZE_T read = 0;
    return ReadProcessMemory(process, (const void *)(uintptr_t)address, output, size, &read) && read == size;
}

/* Read only the owned child's image headers to bound stack return candidates. */
static BOOL image_bounds(HANDLE process, uint64_t base, uint64_t *end)
{
    IMAGE_DOS_HEADER dos;
    IMAGE_NT_HEADERS64 nt;
    if (!read_exact(process, base, &dos, sizeof(dos)) || dos.e_magic != IMAGE_DOS_SIGNATURE ||
        dos.e_lfanew < (LONG)sizeof(dos) || dos.e_lfanew > 0x100000 ||
        base > UINT64_MAX - (uint64_t)dos.e_lfanew) return FALSE;
    if (!read_exact(process, base + (uint64_t)dos.e_lfanew, &nt, sizeof(nt)) ||
        nt.Signature != IMAGE_NT_SIGNATURE || nt.FileHeader.Machine != IMAGE_FILE_MACHINE_AMD64 ||
        nt.OptionalHeader.Magic != IMAGE_NT_OPTIONAL_HDR64_MAGIC ||
        !nt.OptionalHeader.SizeOfImage || base > UINT64_MAX - nt.OptionalHeader.SizeOfImage) return FALSE;
    *end = base + nt.OptionalHeader.SizeOfImage;
    return TRUE;
}

static void dump_failfast(HANDLE process, DWORD thread_id, const EXCEPTION_DEBUG_INFO *exception,
                          uint64_t image_base, uint64_t image_end)
{
    const EXCEPTION_RECORD *record = &exception->ExceptionRecord;
    CONTEXT context;
    HANDLE thread;
    SIZE_T read = 0;
    uint64_t stack[STACK_WORDS];
    unsigned int i, candidates = 0;
    printf("GAMEBRIDGE_DEBUG_EXCEPTION code=%08lx flags=%08lx first_chance=%lu address=%016llx parameters=%lu\n",
           (unsigned long)record->ExceptionCode, (unsigned long)record->ExceptionFlags,
           (unsigned long)exception->dwFirstChance, (unsigned long long)(uintptr_t)record->ExceptionAddress,
           (unsigned long)record->NumberParameters);
    for (i = 0; i < record->NumberParameters && i < EXCEPTION_MAXIMUM_PARAMETERS; i++)
        printf("GAMEBRIDGE_DEBUG_INFO index=%u value=%016llx\n", i,
               (unsigned long long)record->ExceptionInformation[i]);
    thread = OpenThread(THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION, FALSE, thread_id);
    if (!thread) {
        printf("GAMEBRIDGE_DEBUG_CONTEXT_ERROR operation=OpenThread error=%lu\n", (unsigned long)GetLastError());
        return;
    }
    ZeroMemory(&context, sizeof(context));
    context.ContextFlags = CONTEXT_CONTROL | CONTEXT_INTEGER;
    if (!GetThreadContext(thread, &context)) {
        printf("GAMEBRIDGE_DEBUG_CONTEXT_ERROR operation=GetThreadContext error=%lu\n", (unsigned long)GetLastError());
        CloseHandle(thread);
        return;
    }
    CloseHandle(thread);
    printf("GAMEBRIDGE_DEBUG_CONTEXT rip=%016llx rsp=%016llx rbp=%016llx eflags=%08lx\n",
           (unsigned long long)context.Rip, (unsigned long long)context.Rsp,
           (unsigned long long)context.Rbp, (unsigned long)context.EFlags);
    printf("GAMEBRIDGE_DEBUG_REGISTERS rax=%016llx rbx=%016llx rcx=%016llx rdx=%016llx rsi=%016llx rdi=%016llx\n",
           (unsigned long long)context.Rax, (unsigned long long)context.Rbx, (unsigned long long)context.Rcx,
           (unsigned long long)context.Rdx, (unsigned long long)context.Rsi, (unsigned long long)context.Rdi);
    printf("GAMEBRIDGE_DEBUG_REGISTERS r8=%016llx r9=%016llx r10=%016llx r11=%016llx r12=%016llx r13=%016llx r14=%016llx r15=%016llx\n",
           (unsigned long long)context.R8, (unsigned long long)context.R9, (unsigned long long)context.R10,
           (unsigned long long)context.R11, (unsigned long long)context.R12, (unsigned long long)context.R13,
           (unsigned long long)context.R14, (unsigned long long)context.R15);
    if (!image_end || context.Rsp > UINT64_MAX - sizeof(stack)) {
        printf("GAMEBRIDGE_DEBUG_STACK skipped=invalid_image_or_stack_bounds\n");
        return;
    }
    /* ReadProcessMemory may supply a valid partial read at the stack's page boundary. */
    ReadProcessMemory(process, (const void *)(uintptr_t)context.Rsp, stack, sizeof(stack), &read);
    if (read > sizeof(stack)) read = sizeof(stack);
    for (i = 0; i < read / sizeof(stack[0]); i++) {
        if (stack[i] >= image_base && stack[i] < image_end) {
            printf("GAMEBRIDGE_DEBUG_STACK_CANDIDATE slot=%016llx value=%016llx image_rva=%08llx\n",
                   (unsigned long long)(context.Rsp + i * sizeof(stack[0])),
                   (unsigned long long)stack[i], (unsigned long long)(stack[i] - image_base));
            candidates++;
        }
    }
    printf("GAMEBRIDGE_DEBUG_STACK bytes_read=%llu candidates=%u\n", (unsigned long long)read, candidates);
}

static DWORD continue_status(const DEBUG_EVENT *event, BOOL *initial_breakpoint)
{
    if (event->dwDebugEventCode != EXCEPTION_DEBUG_EVENT) return DBG_CONTINUE;
    /* Consume the loader's initial breakpoint; pass all target exceptions through. */
    if (!*initial_breakpoint && event->u.Exception.dwFirstChance &&
        event->u.Exception.ExceptionRecord.ExceptionCode == EXCEPTION_BREAKPOINT) {
        *initial_breakpoint = TRUE;
        return DBG_CONTINUE;
    }
    return DBG_EXCEPTION_NOT_HANDLED;
}

static void close_event_file(const DEBUG_EVENT *event)
{
    if (event->dwDebugEventCode == CREATE_PROCESS_DEBUG_EVENT && event->u.CreateProcessInfo.hFile)
        CloseHandle(event->u.CreateProcessInfo.hFile);
    if (event->dwDebugEventCode == LOAD_DLL_DEBUG_EVENT && event->u.LoadDll.hFile)
        CloseHandle(event->u.LoadDll.hFile);
    /* Debug-event process/thread handles are closed by the OS after their exit events.
     * PROCESS_INFORMATION's own handles remain ours and are closed below. */
}

int wmain(int argc, wchar_t **argv)
{
    STARTUPINFOW startup;
    PROCESS_INFORMATION child;
    DEBUG_EVENT event;
    wchar_t *command, *directory, *separator;
    size_t command_length = 0;
    uint64_t image_base = 0, image_end = 0;
    ULONGLONG deadline;
    DWORD child_exit = STILL_ACTIVE;
    BOOL failfast = FALSE, exited = FALSE, stopping = FALSE, timed_out = FALSE, api_error = FALSE;
    BOOL initial_breakpoint = FALSE;
    int i;
    setvbuf(stdout, NULL, _IONBF, 0);
    if (argc < 2) {
        fprintf(stderr, "Usage: debug-startup.exe TARGET_WINDOWS_PATH [target arguments...]\n");
        return 2;
    }
    command = calloc(COMMAND_CAPACITY, sizeof(*command));
    directory = _wcsdup(argv[1]);
    if (!command || !directory) { free(command); free(directory); return 2; }
    for (i = 1; i < argc; i++) {
        if (!append_argument(command, &command_length, argv[i])) {
            fprintf(stderr, "Target command exceeds Windows command-line limit\n");
            free(command); free(directory); return 2;
        }
    }
    separator = wcsrchr(directory, L'\\');
    if (!separator) separator = wcsrchr(directory, L'/');
    if (separator) {
        /* Retain the slash for drive roots such as Z:\\file.exe. */
        if (separator == directory || (separator == directory + 2 && directory[1] == L':')) separator[1] = 0;
        else *separator = 0;
    } else directory[0] = 0;
    ZeroMemory(&startup, sizeof(startup));
    startup.cb = sizeof(startup);
    ZeroMemory(&child, sizeof(child));
    SetConsoleCtrlHandler(on_control, TRUE);
    if (!CreateProcessW(argv[1], command, NULL, NULL, FALSE, DEBUG_ONLY_THIS_PROCESS, NULL,
                        directory[0] ? directory : NULL, &startup, &child)) {
        printf("GAMEBRIDGE_DEBUG_CREATE_ERROR error=%lu\n", (unsigned long)GetLastError());
        free(command); free(directory); return 2;
    }
    free(command);
    free(directory);
    printf("GAMEBRIDGE_DEBUG_OWNED_CHILD pid=%lu tid=%lu timeout_ms=%u\n",
           (unsigned long)child.dwProcessId, (unsigned long)child.dwThreadId, OBSERVATION_MS);
    if (!DebugSetProcessKillOnExit(TRUE)) {
        printf("GAMEBRIDGE_DEBUG_API_ERROR operation=DebugSetProcessKillOnExit error=%lu\n", (unsigned long)GetLastError());
        api_error = TRUE;
    }
    deadline = GetTickCount64() + OBSERVATION_MS;
    for (;;) {
        ULONGLONG now = GetTickCount64();
        if (!stopping && (now >= deadline || interrupted || api_error)) {
            timed_out = now >= deadline;
            printf("GAMEBRIDGE_DEBUG_STOP timeout=%u interrupted=%u api_error=%u\n",
                   (unsigned)timed_out, (unsigned)(interrupted != 0), (unsigned)api_error);
            /* This handle was returned by our sole CreateProcessW call. */
            if (!TerminateProcess(child.hProcess, DIAGNOSTIC_STOP_CODE) &&
                WaitForSingleObject(child.hProcess, 0) != WAIT_OBJECT_0) {
                printf("GAMEBRIDGE_DEBUG_TERMINATE_ERROR error=%lu\n", (unsigned long)GetLastError());
                api_error = TRUE;
            }
            stopping = TRUE;
            deadline = now + CLEANUP_MS;
        }
        if (stopping && now >= deadline) break;
        if (!WaitForDebugEvent(&event, 250)) {
            DWORD error = GetLastError();
            if (error != ERROR_SEM_TIMEOUT) {
                printf("GAMEBRIDGE_DEBUG_API_ERROR operation=WaitForDebugEvent error=%lu\n", (unsigned long)error);
                api_error = TRUE;
                if (stopping) break;
            }
            continue;
        }
        if (event.dwProcessId != child.dwProcessId) {
            printf("GAMEBRIDGE_DEBUG_UNEXPECTED_PROCESS pid=%lu\n", (unsigned long)event.dwProcessId);
            api_error = TRUE;
        } else if (event.dwDebugEventCode == CREATE_PROCESS_DEBUG_EVENT) {
            image_base = (uint64_t)(uintptr_t)event.u.CreateProcessInfo.lpBaseOfImage;
            if (!image_bounds(child.hProcess, image_base, &image_end)) {
                printf("GAMEBRIDGE_DEBUG_IMAGE_ERROR error=%lu\n", (unsigned long)GetLastError());
                api_error = TRUE;
            } else printf("GAMEBRIDGE_DEBUG_IMAGE base=%016llx end=%016llx\n",
                          (unsigned long long)image_base, (unsigned long long)image_end);
        } else if (event.dwDebugEventCode == EXCEPTION_DEBUG_EVENT &&
                   event.u.Exception.ExceptionRecord.ExceptionCode == (DWORD)0xc0000409) {
            BOOL first_failfast = !failfast;
            failfast = TRUE;
            dump_failfast(child.hProcess, event.dwThreadId, &event.u.Exception, image_base, image_end);
            /* Resume with NOT_HANDLED so the target's original fatal exception exits.
             * Bound teardown separately if the target does not exit as expected. */
            if (!stopping && first_failfast) deadline = GetTickCount64() + CLEANUP_MS;
        } else if (event.dwDebugEventCode == EXIT_PROCESS_DEBUG_EVENT) {
            child_exit = event.u.ExitProcess.dwExitCode;
            exited = TRUE;
        }
        close_event_file(&event);
        if (!ContinueDebugEvent(event.dwProcessId, event.dwThreadId, continue_status(&event, &initial_breakpoint))) {
            printf("GAMEBRIDGE_DEBUG_API_ERROR operation=ContinueDebugEvent error=%lu\n", (unsigned long)GetLastError());
            api_error = TRUE;
        }
        if (exited) break;
    }
    /* Reap only our process handle; never enumerate or kill other Wine processes. */
    if (!exited && WaitForSingleObject(child.hProcess, 0) != WAIT_OBJECT_0)
        TerminateProcess(child.hProcess, DIAGNOSTIC_STOP_CODE);
    {
        BOOL reaped = WaitForSingleObject(child.hProcess, 1000) == WAIT_OBJECT_0;
        if (reaped) GetExitCodeProcess(child.hProcess, &child_exit);
        printf("GAMEBRIDGE_DEBUG_RESULT observed_failfast=%u exit_event=%u child_reaped=%u child_exit=%08lx timeout=%u api_error=%u\n",
               (unsigned)failfast, (unsigned)exited, (unsigned)reaped, (unsigned long)child_exit,
               (unsigned)timed_out, (unsigned)api_error);
        CloseHandle(child.hThread);
        CloseHandle(child.hProcess);
        if (!reaped || api_error) return 2;
    }
    if (timed_out) return 124;
    return failfast ? 0 : 1;
}
