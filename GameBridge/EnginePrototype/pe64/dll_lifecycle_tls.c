/* Valid, nonempty PE TLS directory: guard must reject it before DllMain. */
#include <windows.h>
__declspec(dllexport) const IMAGE_TLS_DIRECTORY64 _tls_used = {0};
__declspec(dllexport) unsigned WINAPI TLSGuardControl(void) { return 0; }
BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID reserved) {
    (void)instance; (void)reason; (void)reserved;
    return TRUE;
}
