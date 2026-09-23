#include "probe.h"
static HANDLE mutex_handle, stage, resume_event;
static DWORD primary_tid;
static DWORD WINAPI contender(LPVOID arg) {
    (void)arg;
    check(GetCurrentThreadId() != primary_tid, 179);
    check(!ReleaseMutex(mutex_handle) && GetLastError() == ERROR_NOT_OWNER, 131);
    check(WaitForSingleObject(mutex_handle, 20) == WAIT_TIMEOUT, 132);
    check(SetEvent(stage), 133);
    check(WaitForSingleObject(resume_event, 5000) == WAIT_OBJECT_0, 134);
    check(WaitForSingleObject(mutex_handle, 5000) == WAIT_OBJECT_0, 135);
    /* Deliberately terminate while owning it: the next waiter must be told. */
    ExitThread(19);
    return 19;
}
static DWORD WINAPI abandoning_worker(LPVOID arg) {
    (void)arg;
    check(WaitForSingleObject(mutex_handle, 5000) == WAIT_OBJECT_0, 201);
    check(SetEvent(stage), 202);
    check(WaitForSingleObject(resume_event, 5000) == WAIT_OBJECT_0, 203);
    Sleep(100); /* Main enters its blocking wait before this owner exits. */
    ExitThread(0);
    return 0;
}
void entry(void) {
    HANDLE alias, thread, pair[2], named_event, named_sem;
    DWORD tid;
    primary_tid = GetCurrentThreadId();
    named_event = CreateEventA(NULL, TRUE, FALSE, "GameBridgeNamedCollision");
    check(named_event != NULL, 171);
    check(!CreateMutexW(NULL, FALSE, L"GameBridgeNamedCollision") && GetLastError() == ERROR_INVALID_HANDLE, 172);
    check(CloseHandle(named_event), 173);
    named_sem = CreateSemaphoreW(NULL, 0, 1, L"GameBridgeNamedCollision");
    check(named_sem != NULL, 174);
    check(!CreateMutexA(NULL, FALSE, "GameBridgeNamedCollision") && GetLastError() == ERROR_INVALID_HANDLE, 175);
    check(CloseHandle(named_sem), 176);
    mutex_handle = CreateMutexA(NULL, TRUE, "GameBridgeMutexProbe");
    check(mutex_handle != NULL && GetLastError() == 0, 120);
    alias = CreateMutexW(NULL, TRUE, L"GameBridgeMutexProbe");
    check(alias != NULL && alias != mutex_handle && GetLastError() == ERROR_ALREADY_EXISTS, 121);
    pair[0] = mutex_handle; pair[1] = alias;
    check(WaitForMultipleObjects(2, pair, TRUE, 0) == WAIT_FAILED && GetLastError() == ERROR_INVALID_PARAMETER, 177);
    check(!CreateEventA(NULL, FALSE, FALSE, "GameBridgeMutexProbe") && GetLastError() == ERROR_INVALID_HANDLE, 178);
    check(WaitForSingleObject(alias, 0) == WAIT_OBJECT_0, 122);
    check(ReleaseMutex(mutex_handle), 123); /* still owned once */
    stage = CreateEventA(NULL, FALSE, FALSE, NULL);
    resume_event = CreateEventA(NULL, FALSE, FALSE, NULL);
    thread = CreateThread(NULL, 0, contender, NULL, 0, &tid);
    check(thread != NULL, 124);
    check(WaitForSingleObject(stage, 5000) == WAIT_OBJECT_0, 125);
    check(ReleaseMutex(alias), 126);
    check(!ReleaseMutex(alias) && GetLastError() == ERROR_NOT_OWNER, 127);
    check(SetEvent(resume_event), 128);
    check(WaitForSingleObject(thread, 5000) == WAIT_OBJECT_0, 129);
    check(WaitForSingleObject(mutex_handle, INFINITE) == WAIT_ABANDONED, 130);
    check(ReleaseMutex(mutex_handle), 136);
    /* Failed wait-all must not consume the available auto-reset event. */
    pair[0] = stage; pair[1] = resume_event;
    check(SetEvent(stage), 137);
    check(WaitForMultipleObjects(2, pair, TRUE, 0) == WAIT_TIMEOUT, 138);
    check(WaitForSingleObject(stage, 0) == WAIT_OBJECT_0, 139);
    pair[0] = stage; pair[1] = mutex_handle;
    check(WaitForMultipleObjects(2, pair, FALSE, 0) == WAIT_OBJECT_0 + 1, 140);
    check(ReleaseMutex(alias), 141);
    check(SetEvent(stage), 142);
    check(WaitForMultipleObjects(2, pair, TRUE, 0) == WAIT_OBJECT_0, 143);
    check(ReleaseMutex(alias), 144);
    check(WaitForSingleObject(stage, 0) == WAIT_TIMEOUT, 145);
    check(CloseHandle(thread), 204);
    for (unsigned mode = 0; mode < 3; ++mode) {
        thread = CreateThread(NULL, 0, abandoning_worker, NULL, 0, &tid);
        check(thread != NULL, 205);
        check(WaitForSingleObject(stage, 5000) == WAIT_OBJECT_0, 206);
        check(SetEvent(resume_event), 207);
        pair[0] = stage; pair[1] = mutex_handle;
        if (mode == 0) {
            check(WaitForSingleObject(mutex_handle, INFINITE) == WAIT_ABANDONED, 208);
        } else if (mode == 1) {
            check(WaitForMultipleObjects(2, pair, FALSE, INFINITE) == WAIT_ABANDONED_0 + 1, 209);
        } else {
            check(WaitForSingleObject(thread, 5000) == WAIT_OBJECT_0, 210);
            /* Failure must leave the abandonment marker unconsumed. */
            check(WaitForMultipleObjects(2, pair, TRUE, 0) == WAIT_TIMEOUT, 211);
            check(SetEvent(stage), 212);
            check(WaitForMultipleObjects(2, pair, TRUE, INFINITE) == WAIT_ABANDONED_0 + 1, 213);
        }
        check(ReleaseMutex(alias), 214);
        check(WaitForSingleObject(thread, 5000) == WAIT_OBJECT_0, 215);
        check(CloseHandle(thread), 216);
    }
    check(CloseHandle(alias) && CloseHandle(mutex_handle), 146);
    alias = CreateMutexA(NULL, FALSE, "GameBridgeMutexProbe");
    check(alias != NULL && GetLastError() == 0, 147); /* last close destroys name */
    check(!ReleaseMutex((HANDLE)0xdeadbeef) && GetLastError() == ERROR_INVALID_HANDLE, 148);
    check(CloseHandle(alias) && CloseHandle(stage) && CloseHandle(resume_event), 149);
    report("GAMEBRIDGE_MUTEX_OWNERSHIP_ABANDONMENT_OK\n");
    ExitProcess(0);
}
