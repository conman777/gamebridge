#include "probe.h"
typedef unsigned (WINAPI *ReadState)(void);
typedef void (WINAPI *SetTarget)(volatile unsigned *);
static volatile unsigned parent_detached, dependency_detached;
static HANDLE error_worker_ready;
static volatile LONG error_worker_stop, error_worker_observations;

static DWORD WINAPI error_worker(LPVOID unused) {
    (void)unused;
    SetLastError(0x51a7);
    /* No intervening API here is specified to change last-error. This is a
     * bounded stress control; it cannot force every host-lock interleaving. */
    for (unsigned iteration = 0; iteration < 65536; ++iteration) {
        for (unsigned sample = 0; sample < 16; ++sample) {
            if (GetLastError() != 0x51a7) return 172;
        }
        InterlockedIncrement(&error_worker_observations);
        if (iteration == 0) {
            /* Readiness proves a completed sentinel sample, not just startup.
             * SetEvent may change last-error, so restore our sentinel after it. */
            if (!SetEvent(error_worker_ready)) return 171;
            SetLastError(0x51a7);
        }
        if (InterlockedCompareExchange(&error_worker_stop, 0, 0)) return 0;
    }
    return 173; /* Main did not finish while the worker was observing. */
}

static void check_callback_thread_errors(void) {
    HMODULE dep = LoadLibraryA("dll_lifecycle_dep.dll");
    check(dep != NULL, 174);
    error_worker_ready = CreateEventA(NULL, TRUE, FALSE, NULL);
    check(error_worker_ready != NULL, 175);
    HANDLE worker = CreateThread(NULL, 0, error_worker, NULL, 0, NULL);
    check(worker != NULL, 176);
    HANDLE first_result[2] = {error_worker_ready, worker};
    DWORD first_wait = WaitForMultipleObjects(2, first_result, FALSE, 5000);
    if (first_wait != WAIT_OBJECT_0) {
        DWORD early_code = STILL_ACTIVE;
        if (GetExitCodeThread(worker, &early_code) && early_code != STILL_ACTIVE && early_code != 0)
            ExitProcess(early_code);
        check(0, 177);
    }
    check(InterlockedCompareExchange(&error_worker_observations, 0, 0) > 0, 178);
    for (unsigned iteration = 0; iteration < 16; ++iteration) {
        SetLastError(0x2468);
        check(LoadLibraryA("dll_lifecycle_fail.dll") == NULL, 179);
        check(GetLastError() == 1114, 180);
        HMODULE parent = LoadLibraryA("dll_lifecycle_parent.dll");
        check(parent != NULL && FreeLibrary(parent), 181);
    }
    InterlockedExchange(&error_worker_stop, 1);
    check(WaitForSingleObject(worker, 5000) == WAIT_OBJECT_0, 182);
    DWORD code = ~0u;
    check(GetExitCodeThread(worker, &code), 183);
    if (code != 0) ExitProcess(code);
    check(CloseHandle(worker) && CloseHandle(error_worker_ready), 184);
    check(FreeLibrary(dep), 185);
}

void entry(void) {
    check(GetModuleHandleA("dll_lifecycle_parent.dll") == NULL, 101);
    HMODULE first = LoadLibraryA("dll_lifecycle_parent.dll");
    check(first != NULL, 102);
    check(GetModuleHandleA("dll_lifecycle_parent.dll") == first, 103);
    check(*(const unsigned short *)first == 0x5a4d, 104);
    ReadState parent_state = (ReadState)GetProcAddress(first, "ParentState");
    ReadState parent_count = (ReadState)GetProcAddress(first, "ParentAttachCount");
    SetTarget parent_target = (SetTarget)GetProcAddress(first, "ParentDetachTarget");
    check(parent_state && parent_count && parent_target, 105);
    check(parent_state() == 0x1234 && parent_count() == 1, 106);
    HMODULE dependency = GetModuleHandleA("dll_lifecycle_dep.dll");
    check(dependency != NULL, 107);
    ReadState dependency_count = (ReadState)GetProcAddress(dependency, "DependencyAttachCount");
    SetTarget dependency_target = (SetTarget)GetProcAddress(dependency, "DependencyDetachTarget");
    check(dependency_count && dependency_target && dependency_count() == 1, 108);
    parent_target(&parent_detached);
    dependency_target(&dependency_detached);
    HMODULE second = LoadLibraryA("dll_lifecycle_parent");
    check(second == first && parent_count() == 1 && dependency_count() == 1, 109);
    check(FreeLibrary(first) && parent_state() == 0x1234, 110);
    check(parent_detached == 0 && dependency_detached == 0, 111);
    check(FreeLibrary(second), 112);
    check(parent_detached == 1 && dependency_detached == 1, 113);
    check(GetModuleHandleA("dll_lifecycle_parent.dll") == NULL, 114);
    check(GetModuleHandleA("dll_lifecycle_dep.dll") == NULL, 115);
    check(!FreeLibrary(second), 116);
    /* A preloaded dependency survives rollback; failing entrypoints detach. */
    HMODULE failure_dep = LoadLibraryA("dll_lifecycle_dep.dll");
    check(failure_dep != NULL, 126);
    ReadState failure_events = (ReadState)GetProcAddress(failure_dep, "FailureEvents");
    check(failure_events && failure_events() == 0, 127);
    /* Failed attach must fail every time; no half-loaded parent may remain. */
    for (unsigned i = 0; i < 2; ++i) {
        check(LoadLibraryA("dll_lifecycle_fail.dll") == NULL, 117);
        check(GetLastError() == 1114, 118);
        check(GetModuleHandleA("dll_lifecycle_fail.dll") == NULL, 119);
        check(GetModuleHandleA("dll_lifecycle_dep.dll") == failure_dep, 120);
        check(failure_events() == (i == 0 ? 12 : 1212), 128);
    }
    check(FreeLibrary(failure_dep), 129);
    check(GetModuleHandleA("dll_lifecycle_dep.dll") == NULL, 130);
    /* Mapping/dependency failures also roll back registration on every try. */
    for (unsigned i = 0; i < 2; ++i) {
        check(LoadLibraryA("dll_lifecycle_missing.dll") == NULL, 132);
        check(GetModuleHandleA("dll_lifecycle_missing.dll") == NULL, 133);
        check(LoadLibraryA("dll_lifecycle_missing_export.dll") == NULL, 134);
        check(GetModuleHandleA("dll_lifecycle_missing_export.dll") == NULL, 135);
        check(GetModuleHandleA("dll_lifecycle_dep.dll") == NULL, 136);
    }
    /* A fresh load must rerun attachment after actual unload/rollback. */
    HMODULE fresh = LoadLibraryA("dll_lifecycle_parent.dll");
    check(fresh != NULL, 121);
    parent_count = (ReadState)GetProcAddress(fresh, "ParentAttachCount");
    check(parent_count && parent_count() == 1, 122);
    check(FreeLibrary(fresh), 123);
    check(LoadLibraryA("dll_lifecycle_tls.dll") == NULL, 124);
    check(GetLastError() == ERROR_NOT_SUPPORTED, 131);
    check(GetModuleHandleA("dll_lifecycle_tls.dll") == NULL, 125);
    /* HMODULE is the actual image base, even below virtual-module handles. */
    HMODULE lowbase = LoadLibraryA("dll_lifecycle_lowbase.dll");
    check(lowbase == (HMODULE)0x10000000, 137);
    ReadState lowbase_export = (ReadState)GetProcAddress(lowbase, "D3D11CreateDevice");
    check(lowbase_export && lowbase_export() == 0x6742, 138);
    check(FreeLibrary(lowbase), 139);
    /* No-export DLLs still execute their real entrypoint and final detach. */
    HMODULE noexport_dep = LoadLibraryA("dll_lifecycle_dep.dll");
    check(noexport_dep != NULL, 140);
    ReadState noexport_events = (ReadState)GetProcAddress(noexport_dep, "NoExportEvents");
    check(noexport_events && noexport_events() == 0, 141);
    HMODULE noexports = LoadLibraryA("dll_lifecycle_noexports.dll");
    check(noexports != NULL && noexport_events() == 1, 142);
    check(GetProcAddress(noexports, "NoSuchExport") == NULL, 143);
    check(FreeLibrary(noexports) && noexport_events() == 12, 144);
    check(GetModuleHandleA("dll_lifecycle_noexports.dll") == NULL, 145);
    check(FreeLibrary(noexport_dep), 146);
    check_callback_thread_errors();
    report("GAMEBRIDGE_DLL_LIFECYCLE_OK\n");
    ExitProcess(0);
}
