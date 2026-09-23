/* Minimal authored PE64 DLL used to distinguish per-module export lookup. */
#include <windows.h>

__declspec(dllexport) int WINAPI D3D11CreateDevice(void) {
    return 0x1357;
}

BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID reserved) {
    (void)instance;
    (void)reason;
    (void)reserved;
    return TRUE;
}
