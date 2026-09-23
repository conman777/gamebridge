/* GameBridge diagnostic: forward to the unmodified Valve browser helper with
 * CPU rendering in one process. This is a temporary experiment, not a shipping
 * default. The same flag combination is documented by the implementer at
 * https://github.com/notpop/steam-on-m1-wine/tree/main/wrapper
 * No Steam credentials, arguments, or browser content are logged.
 */
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#include <windows.h>
#include <wchar.h>
#include <stdlib.h>
#include <string.h>

static void status(const wchar_t *directory, const char *message) {
    wchar_t path[32768];
    if (wcslen(directory) + 40 >= 32768) return;
    wcscpy(path, directory);
    wcscat(path, L"gamebridge-browser-probe.log");
    HANDLE log = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE,
                            NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (log != INVALID_HANDLE_VALUE) {
        DWORD written;
        WriteFile(log, message, (DWORD)strlen(message), &written, NULL);
        CloseHandle(log);
    }
}

int wmain(void) {
    wchar_t directory[32768];
    DWORD length = GetModuleFileNameW(NULL, directory, 32768);
    if (!length || length >= 32768) return 120;
    wchar_t *slash = wcsrchr(directory, L'\\');
    if (!slash) return 121;
    slash[1] = 0;
    wchar_t real[32768];
    if (wcslen(directory) + 42 >= 32768) return 122;
    wcscpy(real, directory);
    wcscat(real, L"steamwebhelper_gamebridge_original.exe");

    const wchar_t *tail = GetCommandLineW();
    int quoted = 0;
    while (*tail) {
        if (*tail == L'"') quoted = !quoted;
        else if ((*tail == L' ' || *tail == L'\t') && !quoted) break;
        ++tail;
    }
    while (*tail == L' ' || *tail == L'\t') ++tail;
    const wchar_t *flags = L" --disable-gpu --single-process ";
    size_t capacity = wcslen(real) + wcslen(flags) + wcslen(tail) + 3;
    if (capacity > 32767) return 123;
    wchar_t *command = calloc(capacity, sizeof(wchar_t));
    if (!command) return 124;
    wcscpy(command, L"\"");
    wcscat(command, real);
    wcscat(command, L"\"");
    wcscat(command, flags);
    wcscat(command, tail);

    STARTUPINFOW startup = {0};
    PROCESS_INFORMATION process = {0};
    startup.cb = sizeof(startup);
    HANDLE job = CreateJobObjectW(NULL, NULL);
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits = {0};
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if (!job || !SetInformationJobObject(job, JobObjectExtendedLimitInformation,
                                        &limits, sizeof(limits))) {
        if (job) CloseHandle(job);
        free(command);
        return 127;
    }
    status(directory, "Launching original helper with diagnostic browser flags.\r\n");
    BOOL started = CreateProcessW(real, command, NULL, NULL, TRUE, CREATE_SUSPENDED, NULL, NULL,
                                 &startup, &process);
    free(command);
    if (!started) {
        status(directory, "Original helper failed to start.\r\n");
        CloseHandle(job);
        return 125;
    }
    if (!AssignProcessToJobObject(job, process.hProcess) ||
        ResumeThread(process.hThread) == (DWORD)-1) {
        TerminateProcess(process.hProcess, 128);
        WaitForSingleObject(process.hProcess, INFINITE);
        CloseHandle(process.hThread);
        CloseHandle(process.hProcess);
        CloseHandle(job);
        status(directory, "Could not supervise original helper.\r\n");
        return 128;
    }
    status(directory, "Original helper started.\r\n");
    CloseHandle(process.hThread);
    WaitForSingleObject(process.hProcess, INFINITE);
    DWORD code = 126;
    GetExitCodeProcess(process.hProcess, &code);
    CloseHandle(process.hProcess);
    CloseHandle(job);
    status(directory, "Original helper exited.\r\n");
    return (int)code;
}
