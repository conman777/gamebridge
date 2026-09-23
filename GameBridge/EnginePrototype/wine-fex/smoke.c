/* Real Windows API smoke executable. No CRT, graphics, account or network access. */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>

struct thread_check { DWORD parent_id, tls_index; };

static DWORD WINAPI check_thread(void *argument)
{
    struct thread_check *check = argument;
    unsigned int marker = 23, i;
    if (GetCurrentThreadId() == check->parent_id) return 10;
    if (TlsGetValue(check->tls_index) != NULL) return 15;
    if (!TlsSetValue(check->tls_index, &marker)) return 11;
    for (i = 0; i < 128; i++) {
        SwitchToThread();
        if (TlsGetValue(check->tls_index) != &marker) return 12;
        SetLastError(0x3142);
        if (GetLastError() != 0x3142) return 13;
    }
    return 0;
}

void entry(void)
{
    static const char message[] = "GAMEBRIDGE_WINDOWS_ENTRY_PASS kernel32=real threads=2 tls=isolated last_error=verified\r\n";
    DWORD written = 0;
    DWORD result, child_id;
    unsigned int marker = 17, i;
    struct thread_check check;
    HANDLE output = GetStdHandle(STD_OUTPUT_HANDLE);
    HANDLE thread;
    if (!GetCurrentProcessId() || !GetCurrentThreadId()) ExitProcess(2);
    SetLastError(0x7351);
    if (GetLastError() != 0x7351) ExitProcess(4);
    check.parent_id = GetCurrentThreadId();
    check.tls_index = TlsAlloc();
    if (check.tls_index == TLS_OUT_OF_INDEXES || !TlsSetValue(check.tls_index, &marker)) ExitProcess(5);
    thread = CreateThread(NULL, 0, check_thread, &check, 0, &child_id);
    if (!thread || !child_id || child_id == check.parent_id) ExitProcess(6);
    for (i = 0; i < 128; i++) {
        SwitchToThread();
        if (TlsGetValue(check.tls_index) != &marker) ExitProcess(7);
        SetLastError(0x7351);
        if (GetLastError() != 0x7351) ExitProcess(8);
    }
    if (WaitForSingleObject(thread, 5000) != WAIT_OBJECT_0 ||
        !GetExitCodeThread(thread, &result) || result) ExitProcess(9);
    /* Check after the child has certainly written its value; scheduling cannot
     * make a broken process-global TLS implementation pass this assertion. */
    if (TlsGetValue(check.tls_index) != &marker) ExitProcess(16);
    if (!CloseHandle(thread) || !TlsFree(check.tls_index)) ExitProcess(14);
    if (!WriteFile(output, message, sizeof(message) - 1, &written, NULL) ||
        written != sizeof(message) - 1) ExitProcess(3);
    ExitProcess(0);
}
