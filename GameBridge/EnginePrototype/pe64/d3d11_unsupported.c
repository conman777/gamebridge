#define COBJMACROS
#include "probe.h"
#include <d3d11.h>
void entry(void) {
    HMODULE library = LoadLibraryA("d3d11.dll");
    check(library != NULL, 72);
    PFN_D3D11_CREATE_DEVICE create = (PFN_D3D11_CREATE_DEVICE)GetProcAddress(library, "D3D11CreateDevice");
    check(create != NULL, 73);
    ID3D11Device *device = NULL;
    ID3D11DeviceContext *context = NULL;
    D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0;
    check(SUCCEEDED(create(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, &level, 1,
                          D3D11_SDK_VERSION, &device, NULL, &context)), 74);
    report("GAMEBRIDGE_D3D11_BEFORE_UNSUPPORTED_DRAW\n");
    ID3D11DeviceContext_Draw(context, 3, 0);
    report("GAMEBRIDGE_D3D11_FALSE_DRAW_SUCCESS\n");
    ExitProcess(75);
}
