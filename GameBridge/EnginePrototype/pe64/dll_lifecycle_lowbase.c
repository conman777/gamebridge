/* Authored low-image-base DLL: the export must remain a real guest call. */
#include <windows.h>
__declspec(dllexport) unsigned WINAPI D3D11CreateDevice(void) { return 0x6742; }
BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID reserved) {
    (void)reason;
    return instance == (HINSTANCE)0x10000000 && reserved == NULL;
}
