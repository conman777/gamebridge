#include "probe.h"

typedef int(WINAPI *PFN_STUB_CREATE_DEVICE)(void);

void entry(void) {
    HMODULE kernel32;
    HMODULE stub;
    FARPROC kernel_before;
    FARPROC kernel_after;
    FARPROC first;
    FARPROC second;
    FARPROC absent;
    int value;

    kernel32 = GetModuleHandleA("kernel32.dll");
    check(kernel32 != NULL, 60);

    /* The ordinary system module must not inherit D3D11's fake export. */
    kernel_before = GetProcAddress(kernel32, "D3D11CreateDevice");
    check(kernel_before == NULL, 61);

    stub = LoadLibraryA("gamebridge_export_stub.dll");
    check(stub != NULL, 62);

    first = GetProcAddress(stub, "D3D11CreateDevice");
    check(first != NULL, 63);
    value = ((PFN_STUB_CREATE_DEVICE)first)();
    check(value == 0x1357, 64);

    absent = GetProcAddress(stub, "D3D11CreateDeviceMissing");
    check(absent == NULL, 65);

    second = GetProcAddress(stub, "D3D11CreateDevice");
    check(second == first, 66);
    value = ((PFN_STUB_CREATE_DEVICE)second)();
    check(value == 0x1357, 67);

    kernel_after = GetProcAddress(kernel32, "D3D11CreateDevice");
    check(kernel_after == NULL, 68);

    check(FreeLibrary(stub), 69);
    report("GAMEBRIDGE_D3D11_EXPORT_ISOLATION_OK\n");
    ExitProcess(0);
}
