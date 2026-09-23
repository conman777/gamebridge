/* DirectX 11 / Shader Model 5 / presentation probe, independent of Steam. */
#define COBJMACROS
#include <windows.h>
#include <initguid.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
static double samples[200000];
static int compare_sample(const void *a, const void *b) { double x=*(const double*)a,y=*(const double*)b; return (x>y)-(x<y); }

typedef HRESULT (WINAPI *CreateDeviceAndSwapChain)(IDXGIAdapter *, D3D_DRIVER_TYPE,
    HMODULE, UINT, const D3D_FEATURE_LEVEL *, UINT, UINT, const DXGI_SWAP_CHAIN_DESC *,
    IDXGISwapChain **, ID3D11Device **, D3D_FEATURE_LEVEL *, ID3D11DeviceContext **);
typedef HRESULT (WINAPI *Compile)(const void *, SIZE_T, const char *, const D3D_SHADER_MACRO *,
    ID3DInclude *, const char *, const char *, UINT, UINT, ID3DBlob **, ID3DBlob **);

static const char shader[] =
    "struct V {float4 p:SV_Position;float4 c:COLOR;};"
    "V vs(uint id:SV_VertexID) { V o;"
    "if(id==0){o.p=float4(0,0.7,0,1);o.c=float4(1,0,0,1);}"
    "else if(id==1){o.p=float4(0.7,-0.7,0,1);o.c=float4(0,1,0,1);}"
    "else{o.p=float4(-0.7,-0.7,0,1);o.c=float4(0,0,1,1);}return o;}"
    "float4 ps(V i):SV_Target{return i.c;}";

static int error(const char *stage, HRESULT hr) {
    printf("%s=0x%08lx\n", stage, (unsigned long)hr);
    return 1;
}

int main(int argc, char **argv) {
    UINT sync = argc > 1 ? (UINT)atoi(argv[1]) : 0;
    if (sync > 1) return 10;
    LARGE_INTEGER frequency; QueryPerformanceFrequency(&frequency);
    unsigned sample_count=0;
    setvbuf(stdout, NULL, _IONBF, 0);
    HINSTANCE instance = GetModuleHandleW(NULL);
    WNDCLASSW cls = {0};
    cls.lpfnWndProc = DefWindowProcW;
    cls.hInstance = instance;
    cls.lpszClassName = L"GameBridgeD3D11Probe";
    if (!RegisterClassW(&cls)) return 2;
    RECT desired = {0, 0, 640, 360};
    if (!AdjustWindowRect(&desired, WS_OVERLAPPEDWINDOW, FALSE)) return 11;
    HWND window = CreateWindowW(cls.lpszClassName,
        L"GameBridge DirectX 11 test — closes automatically", WS_OVERLAPPEDWINDOW,
        CW_USEDEFAULT, CW_USEDEFAULT, desired.right - desired.left,
        desired.bottom - desired.top, NULL, NULL, instance, NULL);
    if (!window) return 3;
    RECT client;
    GetClientRect(window, &client);
    printf("client_size=%ldx%ld target_buffer=640x360\n", client.right, client.bottom);
    HMODULE d3d = LoadLibraryW(L"d3d11.dll");
    HMODULE compiler = LoadLibraryW(L"d3dcompiler_47.dll");
    if (!d3d || !compiler) return 4;
    CreateDeviceAndSwapChain create = (CreateDeviceAndSwapChain)GetProcAddress(d3d, "D3D11CreateDeviceAndSwapChain");
    Compile compile = (Compile)GetProcAddress(compiler, "D3DCompile");
    if (!create || !compile) return 5;
    DXGI_SWAP_CHAIN_DESC desc = {0};
    desc.BufferDesc.Width = 640;
    desc.BufferDesc.Height = 360;
    desc.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 1;
    desc.OutputWindow = window;
    desc.Windowed = TRUE;
    desc.SwapEffect = DXGI_SWAP_EFFECT_DISCARD;
    IDXGISwapChain *swapchain = NULL;
    ID3D11Device *device = NULL;
    ID3D11DeviceContext *context = NULL;
    D3D_FEATURE_LEVEL requested = D3D_FEATURE_LEVEL_11_0, actual = 0;
    HRESULT hr = create(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, &requested, 1,
        D3D11_SDK_VERSION, &desc, &swapchain, &device, &actual, &context);
    if (FAILED(hr)) return error("create_device_and_swapchain", hr);
    printf("device_and_swapchain=pass feature_level=0x%x\n", actual);
    ID3D11Texture2D *buffer = NULL;
    hr = IDXGISwapChain_GetBuffer(swapchain, 0, &IID_ID3D11Texture2D, (void **)&buffer);
    if (FAILED(hr)) return error("get_buffer", hr);
    ID3D11RenderTargetView *view = NULL;
    hr = ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)buffer, NULL, &view);
    if (FAILED(hr)) return error("create_view", hr);
    ID3DBlob *vs_blob = NULL, *ps_blob = NULL, *errors = NULL;
    hr = compile(shader, strlen(shader), "gamebridge-probe", NULL, NULL,
        "vs", "vs_5_0", 0, 0, &vs_blob, &errors);
    if (FAILED(hr)) {
        if (errors) printf("shader_error=%s\n", (char *)ID3D10Blob_GetBufferPointer(errors));
        return error("compile_vertex_shader_5_0", hr);
    }
    if (errors) { ID3D10Blob_Release(errors); errors = NULL; }
    hr = compile(shader, strlen(shader), "gamebridge-probe", NULL, NULL,
        "ps", "ps_5_0", 0, 0, &ps_blob, &errors);
    if (FAILED(hr)) return error("compile_pixel_shader_5_0", hr);
    if (errors) ID3D10Blob_Release(errors);
    ID3D11VertexShader *vs = NULL;
    ID3D11PixelShader *ps = NULL;
    hr = ID3D11Device_CreateVertexShader(device, ID3D10Blob_GetBufferPointer(vs_blob), ID3D10Blob_GetBufferSize(vs_blob), NULL, &vs);
    if (FAILED(hr)) return error("create_vertex_shader_5_0", hr);
    hr = ID3D11Device_CreatePixelShader(device, ID3D10Blob_GetBufferPointer(ps_blob), ID3D10Blob_GetBufferSize(ps_blob), NULL, &ps);
    if (FAILED(hr)) return error("create_pixel_shader_5_0", hr);
    printf("shader_model_5=pass\n");
    D3D11_VIEWPORT viewport = {0, 0, 640, 360, 0, 1};
    ID3D11DeviceContext_RSSetViewports(context, 1, &viewport);
    ID3D11DeviceContext_OMSetRenderTargets(context, 1, &view, NULL);
    ID3D11DeviceContext_IASetPrimitiveTopology(context, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11DeviceContext_VSSetShader(context, vs, NULL, 0);
    ID3D11DeviceContext_PSSetShader(context, ps, NULL, 0);
    ShowWindow(window, SW_SHOW);
    unsigned frames = 0;
    int shader_pixel_verified = 0;
    ULONGLONG until = GetTickCount64() + 10000;
    while (GetTickCount64() < until && IsWindow(window)) {
        MSG msg;
        while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        const float background[] = {0.04f, 0.08f, 0.12f, 1.f};
        ID3D11DeviceContext_ClearRenderTargetView(context, view, background);
        ID3D11DeviceContext_Draw(context, 3, 0);
        if (!frames) {
            D3D11_TEXTURE2D_DESC read_desc;
            ID3D11Texture2D_GetDesc(buffer, &read_desc);
            read_desc.Usage = D3D11_USAGE_STAGING;
            read_desc.BindFlags = 0;
            read_desc.MiscFlags = 0;
            read_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
            ID3D11Texture2D *readback = NULL;
            hr = ID3D11Device_CreateTexture2D(device, &read_desc, NULL, &readback);
            if (FAILED(hr)) return error("create_shader_readback", hr);
            ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)readback, (ID3D11Resource *)buffer);
            D3D11_MAPPED_SUBRESOURCE mapped;
            hr = ID3D11DeviceContext_Map(context, (ID3D11Resource *)readback, 0, D3D11_MAP_READ, 0, &mapped);
            if (FAILED(hr)) return error("map_shader_readback", hr);
            unsigned char *rgba = (unsigned char *)mapped.pData +
                mapped.RowPitch * (read_desc.Height / 2) + 4 * (read_desc.Width / 2);
            shader_pixel_verified = rgba[0] > 64 && rgba[1] > 32 && rgba[2] > 32 && rgba[3] == 255;
            printf("shader_pixel_rgba=%u,%u,%u,%u pass=%d\n", rgba[0], rgba[1], rgba[2], rgba[3], shader_pixel_verified);
            ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)readback, 0);
            ID3D11Texture2D_Release(readback);
            if (!shader_pixel_verified) return 7;
        }
        LARGE_INTEGER begin,end; QueryPerformanceCounter(&begin);
        hr = IDXGISwapChain_Present(swapchain, sync, 0);
        QueryPerformanceCounter(&end);
        if (frames > 30 && sample_count < 200000) samples[sample_count++]=1000.0*(end.QuadPart-begin.QuadPart)/frequency.QuadPart;
        if (FAILED(hr)) return error("present", hr);
        ++frames;

    }
    printf("presented_frames=%u device_removed=0x%08lx\n", frames,
        (unsigned long)ID3D11Device_GetDeviceRemovedReason(device));
    if (sample_count) {
        qsort(samples,sample_count,sizeof(double),compare_sample);
        printf("present_call_ms sync=%u n=%u p50=%.3f p99=%.3f max=%.3f\n",sync,sample_count,samples[sample_count/2],samples[(sample_count-1)*99/100],samples[sample_count-1]);
    }
    ID3D11DeviceContext_ClearState(context);
    ID3D11PixelShader_Release(ps);
    ID3D11VertexShader_Release(vs);
    ID3D10Blob_Release(ps_blob);
    ID3D10Blob_Release(vs_blob);
    ID3D11RenderTargetView_Release(view);
    ID3D11Texture2D_Release(buffer);
    IDXGISwapChain_Release(swapchain);
    ID3D11DeviceContext_Release(context);
    ID3D11Device_Release(device);
    DestroyWindow(window);
    return frames > 0 && shader_pixel_verified ? 0 : 6;
}
