/* Standalone graphics test. No Steam or game files are read. */
#define COBJMACROS
#include <windows.h>
#include <d3d11.h>
#include <stdio.h>

typedef HRESULT (WINAPI *CreateDevice)(IDXGIAdapter *, D3D_DRIVER_TYPE, HMODULE,
    UINT, const D3D_FEATURE_LEVEL *, UINT, UINT, ID3D11Device **,
    D3D_FEATURE_LEVEL *, ID3D11DeviceContext **);

int main(void) {
    setvbuf(stdout, NULL, _IONBF, 0);
    HMODULE library = LoadLibraryW(L"d3d11.dll");
    if (!library) {
        printf("d3d11_load_error=%lu\n", GetLastError());
        return 1;
    }
    CreateDevice create = (CreateDevice)GetProcAddress(library, "D3D11CreateDevice");
    if (!create) return 2;
    D3D_FEATURE_LEVEL levels[] = {D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_1};
    int success = 0;
    for (unsigned i = 0; i < 2; ++i) {
        ID3D11Device *device = NULL;
        ID3D11DeviceContext *context = NULL;
        D3D_FEATURE_LEVEL actual = 0;
        HRESULT hr = create(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0,
                            &levels[i], 1, D3D11_SDK_VERSION,
                            &device, &actual, &context);
        printf("requested=0x%x result=0x%08lx actual=0x%x\n", levels[i], (unsigned long)hr, actual);
        if (SUCCEEDED(hr) && device && context) {
            D3D11_TEXTURE2D_DESC description = {0};
            description.Width = 4;
            description.Height = 4;
            description.MipLevels = 1;
            description.ArraySize = 1;
            description.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
            description.SampleDesc.Count = 1;
            description.Usage = D3D11_USAGE_DEFAULT;
            description.BindFlags = D3D11_BIND_RENDER_TARGET;
            ID3D11Texture2D *texture = NULL;
            hr = ID3D11Device_CreateTexture2D(device, &description, NULL, &texture);
            ID3D11RenderTargetView *view = NULL;
            if (SUCCEEDED(hr)) hr = ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)texture, NULL, &view);
            if (SUCCEEDED(hr)) {
                const float color[] = {0.25f, 0.5f, 0.75f, 1.f};
                ID3D11DeviceContext_ClearRenderTargetView(context, view, color);
                description.Usage = D3D11_USAGE_STAGING;
                description.BindFlags = 0;
                description.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
                ID3D11Texture2D *readback = NULL;
                hr = ID3D11Device_CreateTexture2D(device, &description, NULL, &readback);
                if (SUCCEEDED(hr)) {
                    ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)readback, (ID3D11Resource *)texture);
                    D3D11_MAPPED_SUBRESOURCE mapped;
                    hr = ID3D11DeviceContext_Map(context, (ID3D11Resource *)readback, 0, D3D11_MAP_READ, 0, &mapped);
                    if (SUCCEEDED(hr)) {
                        unsigned char *rgba = mapped.pData;
                        int pixels_match = (rgba[0] == 63 || rgba[0] == 64) &&
                            (rgba[1] == 127 || rgba[1] == 128) &&
                            (rgba[2] == 191 || rgba[2] == 192) && rgba[3] == 255;
                        printf("readback_rgba=%u,%u,%u,%u pass=%d\n", rgba[0], rgba[1], rgba[2], rgba[3], pixels_match);
                        if (i == 0 && pixels_match) success = 1;
                        ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)readback, 0);
                    }
                    ID3D11Texture2D_Release(readback);
                }
            }
            printf("render_readback_result=0x%08lx\n", (unsigned long)hr);
            if (view) ID3D11RenderTargetView_Release(view);
            if (texture) ID3D11Texture2D_Release(texture);
            ID3D11DeviceContext_Release(context);
            ID3D11Device_Release(device);
        }
    }
    FreeLibrary(library);
    return success ? 0 : 3;
}
