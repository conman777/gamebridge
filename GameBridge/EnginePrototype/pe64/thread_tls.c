#include "probe.h"

static DWORD tls_index;
static HANDLE ready;
static volatile LONG worker_result;

static DWORD WINAPI worker(LPVOID arg) {
    check(arg == (LPVOID)0x4567, 45);
    check(TlsGetValue(tls_index) == NULL, 46);
    check(TlsSetValue(tls_index, (LPVOID)0x2222), 47);
    check(TlsGetValue(tls_index) == (LPVOID)0x2222, 48);
    worker_result = 0x123456;
    check(SetEvent(ready), 49);
    ExitThread(17);
    return 17;
}
void entry(void) {
    DWORD thread_id = 0, exit_code = 0;
    HANDLE thread;
    tls_index = TlsAlloc();
    check(tls_index != TLS_OUT_OF_INDEXES, 40);
    check(TlsSetValue(tls_index, (LPVOID)0x1111), 41);
    ready = CreateEventA(NULL, FALSE, FALSE, NULL);
    check(ready != NULL && ready != INVALID_HANDLE_VALUE, 42);
    check(WaitForSingleObject(ready, 0) == WAIT_TIMEOUT, 43);
    thread = CreateThread(NULL, 0, worker, (LPVOID)0x4567, 0, &thread_id);
    check(thread != NULL && thread != INVALID_HANDLE_VALUE && thread_id != 0, 44);
    check(WaitForSingleObject(ready, 5000) == WAIT_OBJECT_0, 50);
    check(worker_result == 0x123456, 51);
    check(WaitForSingleObject(thread, 5000) == WAIT_OBJECT_0, 52);
    check(GetExitCodeThread(thread, &exit_code) && exit_code == 17, 53);
    check(TlsGetValue(tls_index) == (LPVOID)0x1111, 54);
    check(WaitForSingleObject(ready, 0) == WAIT_TIMEOUT, 55);
    check(CloseHandle(thread) && CloseHandle(ready), 56);
    report("GAMEBRIDGE_THREAD_TLS_EVENT_OK\n");
    ExitProcess(0);
}
