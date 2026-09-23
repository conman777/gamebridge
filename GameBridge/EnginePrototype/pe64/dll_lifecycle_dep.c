/* Authored DLL: attachment is observable, not an unconditional TRUE stub. */
#include <windows.h>
static unsigned attach_count;
static unsigned magic;
static unsigned *volatile magic_address = &magic;
static unsigned failure_events;
static unsigned noexport_events;
static volatile unsigned *detach_target;
__declspec(dllexport) void WINAPI RecordFailureEvent(unsigned reason) { failure_events = failure_events * 10 + (reason == DLL_PROCESS_ATTACH ? 1 : 2); }
__declspec(dllexport) unsigned WINAPI FailureEvents(void) { return failure_events; }
__declspec(dllexport) void WINAPI RecordNoExportEvent(unsigned reason) { noexport_events = noexport_events * 10 + (reason == DLL_PROCESS_ATTACH ? 1 : 2); }
__declspec(dllexport) unsigned WINAPI NoExportEvents(void) { return noexport_events; }
__declspec(dllexport) unsigned WINAPI DependencyValue(void) { return *magic_address; }
__declspec(dllexport) unsigned WINAPI DependencyAttachCount(void) { return attach_count; }
__declspec(dllexport) void WINAPI DependencyDetachTarget(volatile unsigned *target) { detach_target = target; }
BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID reserved) {
    if (reason == DLL_PROCESS_ATTACH) {
        if (reserved || *(const unsigned short *)instance != 0x5a4d ||
            GetModuleHandleA("dll_lifecycle_dep.dll") != instance) return FALSE;
        ++attach_count;
        magic = 0x1234;
    } else if (reason == DLL_PROCESS_DETACH) {
        if (detach_target) ++*detach_target;
        magic = 0;
    }
    return TRUE;
}
