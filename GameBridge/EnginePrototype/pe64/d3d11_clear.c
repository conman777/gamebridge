/* Offscreen hardware-device/clear/readback gate; no Steam or game files. */
#define COBJMACROS
#include "probe.h"
#include <d3d11.h>

static void hex_value(const char *label, DWORD value) {
    char text[12] = "0x00000000\n";
    const char digits[] = "0123456789abcdef";
    for (unsigned i = 0; i < 8; ++i) text[9-i] = digits[(value >> (i*4)) & 15];
    report(label);
    report(text);
}
static void require_hr(HRESULT hr, DWORD code) {
    if (FAILED(hr)) {
        hex_value("GAMEBRIDGE_D3D11_FAILED_STAGE=", code);
        hex_value("GAMEBRIDGE_D3D11_HRESULT=", (DWORD)hr);
        ExitProcess(code);
    }
}
void entry(void) {
    report("GAMEBRIDGE_D3D11_PROBE_STARTED\n");
    HMODULE library = LoadLibraryA("d3d11.dll");
    if (!library) {
        DWORD error = GetLastError();
        report("GAMEBRIDGE_D3D11_LIBRARY_UNAVAILABLE\n");
        hex_value("GAMEBRIDGE_D3D11_WIN32_ERROR=", error);
        ExitProcess(110);
    }
    report("GAMEBRIDGE_D3D11_LIBRARY_LOADED\n");
    PFN_D3D11_CREATE_DEVICE create = (PFN_D3D11_CREATE_DEVICE)GetProcAddress(library, "D3D11CreateDevice");
    if (!create) {
        DWORD error = GetLastError();
        report("GAMEBRIDGE_D3D11_ENTRY_UNAVAILABLE\n");
        hex_value("GAMEBRIDGE_D3D11_WIN32_ERROR=", error);
        ExitProcess(111);
    }
    report("GAMEBRIDGE_D3D11_ENTRY_FOUND\n");
    ID3D11Device *device = NULL;
    ID3D11DeviceContext *context = NULL;
    D3D_FEATURE_LEVEL requested = D3D_FEATURE_LEVEL_11_0, obtained = 0;
    require_hr(create(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, &requested, 1,
                      D3D11_SDK_VERSION, &device, &obtained, &context), 112);
    check(device && context && obtained == D3D_FEATURE_LEVEL_11_0, 113);
    report("GAMEBRIDGE_D3D11_DEVICE_CREATED\n");
    D3D11_TEXTURE2D_DESC desc = {0};
    desc.Width = 8; desc.Height = 8; desc.MipLevels = 1; desc.ArraySize = 1;
    desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = D3D11_BIND_RENDER_TARGET;
    ID3D11Texture2D *target = NULL, *staging = NULL;
    ID3D11RenderTargetView *view = NULL;
    require_hr(ID3D11Device_CreateTexture2D(device, &desc, NULL, &target), 114);
    check(target != NULL, 115);
    require_hr(ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)target, NULL, &view), 116);
    check(view != NULL, 117);
    desc.Usage = D3D11_USAGE_STAGING;
    desc.BindFlags = 0; desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    require_hr(ID3D11Device_CreateTexture2D(device, &desc, NULL, &staging), 118);
    check(staging != NULL, 119);
    for (unsigned pass = 0; pass < 2; ++pass) {
        FLOAT color[4] = {pass == 0 ? 1.0f : 0.0f, pass == 0 ? 0.0f : 1.0f, 0.0f, 1.0f};
        ID3D11DeviceContext_ClearRenderTargetView(context, view, color);
        ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)staging, (ID3D11Resource *)target);
        D3D11_MAPPED_SUBRESOURCE map = {0};
        require_hr(ID3D11DeviceContext_Map(context, (ID3D11Resource *)staging, 0, D3D11_MAP_READ, 0, &map), 120);
        check(map.pData && map.RowPitch >= 32, 121);
        int correct = 1;
        for (unsigned y = 0; y < 8; ++y) {
            const BYTE *row = (const BYTE *)map.pData + y * map.RowPitch;
            for (unsigned x = 0; x < 8; ++x) {
                const BYTE *pixel = row + x * 4;
                if (pixel[0] != (pass == 0 ? 255 : 0) ||
                    pixel[1] != (pass == 0 ? 0 : 255) || pixel[2] != 0 || pixel[3] != 255)
                    correct = 0;
            }
        }
        ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)staging, 0);
        check(correct, 122);
    }
    ID3D11RenderTargetView_Release(view);
    ID3D11Texture2D_Release(staging);
    ID3D11Texture2D_Release(target);
    ID3D11DeviceContext_Release(context);
    ID3D11Device_Release(device);
    FreeLibrary(library);
    report("GAMEBRIDGE_D3D11_CLEAR_READBACK_OK\n");
    ExitProcess(0);
}
