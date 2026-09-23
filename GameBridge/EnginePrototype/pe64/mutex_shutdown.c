/* Host runner must require exit 0 and this marker within five seconds.
 * A marker alone proves only that ExitProcess was requested, not completion. */
#include "probe.h"
#include <stdint.h>

static HANDLE held_mutex, ready[2], signaled_event;

static DWORD WINAPI blocked_worker(LPVOID parameter) {
    unsigned index = (unsigned)(uintptr_t)parameter;
    HANDLE pair[2] = {held_mutex, signaled_event};
    DWORD result = index == 0
        ? WaitForSingleObject(held_mutex, 20)
        : WaitForMultipleObjects(2, pair, TRUE, 20);
    check(result == WAIT_TIMEOUT, 161);
    check(SetEvent(ready[index]), 162);
    result = index == 0
        ? WaitForSingleObject(held_mutex, 60000)
        : WaitForMultipleObjects(2, pair, TRUE, 60000);
    /* The owner never releases: this must not return to guest code before
     * ExitProcess stops the process and its workers. */
    report("GAMEBRIDGE_MUTEX_SHUTDOWN_WORKER_RETURNED\n");
    ExitProcess(result == WAIT_TIMEOUT ? 163 : 164);
    return 164;
}

void entry(void) {
    HANDLE workers[2];
    DWORD tid;
    held_mutex = CreateMutexA(NULL, TRUE, NULL);
    signaled_event = CreateEventA(NULL, TRUE, TRUE, NULL);
    ready[0] = CreateEventA(NULL, TRUE, FALSE, NULL);
    ready[1] = CreateEventA(NULL, TRUE, FALSE, NULL);
    check(held_mutex && signaled_event && ready[0] && ready[1], 150);
    for (unsigned i = 0; i < 2; ++i) {
        workers[i] = CreateThread(NULL, 0, blocked_worker, (LPVOID)(uintptr_t)i, 0, &tid);
        check(workers[i] != NULL, 151);
    }
    /* Each worker has completed a contended timed wait before acknowledging.
     * Allow both to enter their long waits, then verify neither has exited. */
    check(WaitForMultipleObjects(2, ready, TRUE, 3000) == WAIT_OBJECT_0, 152);
    Sleep(100);
    check(WaitForSingleObject(workers[0], 0) == WAIT_TIMEOUT, 153);
    check(WaitForSingleObject(workers[1], 0) == WAIT_TIMEOUT, 154);
    check(!TerminateThread(workers[0], 17) && GetLastError() == ERROR_NOT_SUPPORTED, 155);
    check(WaitForSingleObject(workers[0], 0) == WAIT_TIMEOUT, 156);
    report("GAMEBRIDGE_MUTEX_SHUTDOWN_EXIT_REQUESTED\n");
    /* Intentionally retain ownership and open handles until process teardown. */
    ExitProcess(0);
}
