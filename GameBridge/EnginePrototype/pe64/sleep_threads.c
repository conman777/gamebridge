/* Authored thread/sleep control. The host must require exit 0 plus the final
 * marker within five seconds, and reject the worker-returned marker. */
#include "probe.h"
#include <stdint.h>

static HANDLE progress_ready, progress_start, cancel_ready[2];
static volatile LONG progress_count, progress_stop;

static DWORD WINAPI progressing_worker(LPVOID unused) {
    (void)unused;
    if (!SetEvent(progress_ready)) return 201;
    if (WaitForSingleObject(progress_start, 3000) != WAIT_OBJECT_0) return 202;
    for (unsigned iteration = 0; iteration < 100; ++iteration) {
        SetLastError(0x5a17);
        Sleep(20);
        if (GetLastError() != 0x5a17) return 203;
        InterlockedIncrement(&progress_count);
        if (InterlockedCompareExchange(&progress_stop, 0, 0)) return 0;
    }
    return 204;
}

static DWORD WINAPI cancel_worker(LPVOID parameter) {
    unsigned index = (unsigned)(uintptr_t)parameter;
    if (!SetEvent(cancel_ready[index])) return 205;
    Sleep(index == 0 ? 60000 : INFINITE);
    report("GAMEBRIDGE_SLEEP_WORKER_RETURNED\n");
    return 206;
}

void entry(void) {
    LARGE_INTEGER frequency, before, after;
    check(QueryPerformanceFrequency(&frequency) && frequency.QuadPart > 0, 207);
    /* Sleep(0) must return without changing the caller's last-error. */
    SetLastError(0x6b28);
    Sleep(0);
    check(GetLastError() == 0x6b28, 208);

    progress_ready = CreateEventA(NULL, TRUE, FALSE, NULL);
    progress_start = CreateEventA(NULL, TRUE, FALSE, NULL);
    check(progress_ready && progress_start, 209);
    HANDLE progress = CreateThread(NULL, 0, progressing_worker, NULL, 0, NULL);
    check(progress != NULL, 210);
    check(WaitForSingleObject(progress_ready, 3000) == WAIT_OBJECT_0, 211);
    check(SetEvent(progress_start), 212);
    LONG initial = InterlockedCompareExchange(&progress_count, 0, 0);
    SetLastError(0x6b28);
    check(QueryPerformanceCounter(&before), 213);
    Sleep(250);
    check(QueryPerformanceCounter(&after), 214);
    check(GetLastError() == 0x6b28, 215);
    LONGLONG elapsed = after.QuadPart - before.QuadPart;
    check(elapsed >= frequency.QuadPart / 4 && elapsed < frequency.QuadPart * 3, 216);
    /* Several independent worker API/sleep cycles must complete during the
     * primary sleep; one operation racing just after its return cannot pass. */
    check(InterlockedCompareExchange(&progress_count, 0, 0) - initial >= 8, 217);
    InterlockedExchange(&progress_stop, 1);
    check(WaitForSingleObject(progress, 3000) == WAIT_OBJECT_0, 218);
    DWORD exit_code = ~0u;
    check(GetExitCodeThread(progress, &exit_code) && exit_code == 0, 219);
    check(CloseHandle(progress) && CloseHandle(progress_ready) && CloseHandle(progress_start), 220);

    HANDLE canceled[2];
    for (unsigned index = 0; index < 2; ++index) {
        cancel_ready[index] = CreateEventA(NULL, TRUE, FALSE, NULL);
        check(cancel_ready[index] != NULL, 221);
        canceled[index] = CreateThread(NULL, 0, cancel_worker, (LPVOID)(uintptr_t)index, 0, NULL);
        check(canceled[index] != NULL, 222);
    }
    check(WaitForMultipleObjects(2, cancel_ready, TRUE, 3000) == WAIT_OBJECT_0, 223);
    /* Both workers have started. Let them enter finite/infinite sleeps, and
     * reject early returns before requesting process-wide cancellation. */
    Sleep(100);
    check(WaitForSingleObject(canceled[0], 0) == WAIT_TIMEOUT, 224);
    check(WaitForSingleObject(canceled[1], 0) == WAIT_TIMEOUT, 225);
    report("GAMEBRIDGE_SLEEP_THREADS_EXIT_REQUESTED\n");
    ExitProcess(0);
}
