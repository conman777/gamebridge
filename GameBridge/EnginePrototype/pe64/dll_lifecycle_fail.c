#include <windows.h>
__declspec(dllimport) unsigned WINAPI DependencyValue(void);
__declspec(dllimport) void WINAPI RecordFailureEvent(unsigned reason);
static unsigned control = 7;
static unsigned *volatile control_address = &control;
__declspec(dllexport) unsigned WINAPI FailureControl(void) { return *control_address; }
BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID reserved) {
    (void)instance; (void)reserved;
    RecordFailureEvent(reason);
    if (reason == DLL_PROCESS_ATTACH) {
        /* Force a real dependency call before intentional initialization failure. */
        volatile unsigned initialized = DependencyValue();
        (void)initialized;
        return FALSE;
    }
    return TRUE;
}
