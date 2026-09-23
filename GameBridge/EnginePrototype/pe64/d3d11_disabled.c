#include "probe.h"
void entry(void) {
    check(LoadLibraryA("d3d11.dll") == NULL, 70);
    check(GetProcAddress(GetModuleHandleA("kernel32.dll"), "D3D11CreateDevice") == NULL, 71);
    report("GAMEBRIDGE_D3D11_DISABLED_OK\n");
    ExitProcess(0);
}
