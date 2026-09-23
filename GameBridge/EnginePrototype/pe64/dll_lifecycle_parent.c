#include <windows.h>
__declspec(dllimport) unsigned WINAPI DependencyValue(void);
static unsigned attach_count;
static unsigned observed;
static unsigned *volatile observed_address = &observed;
static volatile unsigned *detach_target;
__declspec(dllexport) unsigned WINAPI ParentState(void) { return *observed_address; }
__declspec(dllexport) unsigned WINAPI ParentAttachCount(void) { return attach_count; }
__declspec(dllexport) void WINAPI ParentDetachTarget(volatile unsigned *target) { detach_target = target; }
BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID reserved) {
    if (reason == DLL_PROCESS_ATTACH) {
        if (reserved || GetModuleHandleA("dll_lifecycle_parent.dll") != instance) return FALSE;
        observed = DependencyValue();
        if (observed != 0x1234) return FALSE;
        ++attach_count;
    } else if (reason == DLL_PROCESS_DETACH) {
        /* Dependency must remain initialized throughout its parent's detach. */
        if (detach_target) *detach_target = DependencyValue() == 0x1234 ? 1 : 99;
    }
    return TRUE;
}
