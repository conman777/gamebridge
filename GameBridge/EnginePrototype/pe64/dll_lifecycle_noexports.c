/* No dllexport declarations; build verifies the absent export table. */
#include <windows.h>
__declspec(dllimport) void WINAPI RecordNoExportEvent(unsigned reason);
static unsigned relocation_guard = 0x6e6f;
static unsigned *volatile relocation_guard_address = &relocation_guard;
BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID reserved) {
    /* The dependency occupies our preferred base; this retained absolute
     * pointer must be relocated before the entrypoint is executed. */
    if (!instance || reserved || *relocation_guard_address != 0x6e6f) return FALSE;
    if (reason == DLL_PROCESS_ATTACH || reason == DLL_PROCESS_DETACH)
        RecordNoExportEvent(reason);
    return TRUE;
}
