/* Standalone SM5 resize / swapchain recreation diagnostic. No Steam access. */
#define COBJMACROS
#include <windows.h>
#include <initguid.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <stdio.h>
#include <string.h>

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

static int cancelled;

static LRESULT CALLBACK window_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
    /* Keep the HWND alive until all graphics objects have been released. */
    if (message == WM_CLOSE) { cancelled = 1; return 0; }
    return DefWindowProcW(window, message, wparam, lparam);
}

static int fail(const char *stage, HRESULT hr) {
    printf("failure=%s hr=0x%08lx\n", stage, (unsigned long)hr);
    return 1;
}

static int pump(HWND window) {
    MSG message;
    while (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
        if (message.message == WM_QUIT) cancelled = 1;
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    return !cancelled && IsWindow(window);
}

static int check_size(HWND window, UINT width, UINT height) {
    RECT rect;
    if (!GetClientRect(window, &rect)) return fail("get_client_rect", E_FAIL);
    if (rect.right - rect.left != (LONG)width || rect.bottom - rect.top != (LONG)height)
        return fail("client_size_mismatch", E_FAIL);
    return 0;
}

static int check_pixels(const D3D11_MAPPED_SUBRESOURCE *mapped, UINT width, UINT height) {
    const UINT positions[3][2] = {{width / 2, height / 2}, {width / 2, height / 3}, {4, 4}};
    int passed = 1;
    for (unsigned sample = 0; sample < 3; ++sample) {
        UINT x = positions[sample][0], y = positions[sample][1];
        int expected[4] = {10, 20, 31, 255};
        if (sample < 2) {
            /* Barycentric color at the pixel center, for the shader's triangle. */
            double nx = 2.0 * (x + 0.5) / width - 1.0;
            double ny = 1.0 - 2.0 * (y + 0.5) / height;
            double red = (ny + 0.7) / 1.4;
            double green = ((1.0 - red) + nx / 0.7) / 2.0;
            expected[0] = (int)(255.0 * red + 0.5);
            expected[1] = (int)(255.0 * green + 0.5);
            expected[2] = (int)(255.0 * (1.0 - red - green) + 0.5);
        }
        const unsigned char *rgba = (const unsigned char *)mapped->pData +
            (SIZE_T)mapped->RowPitch * y + 4 * x;
        int sample_passed = 1;
        for (unsigned channel = 0; channel < 4; ++channel) {
            int difference = (int)rgba[channel] - expected[channel];
            if (difference < -3 || difference > 3) sample_passed = 0;
        }
        printf("pixel=%u rgba=%u,%u,%u,%u expected=%d,%d,%d,%d pass=%d\n", sample,
            rgba[0], rgba[1], rgba[2], rgba[3], expected[0], expected[1], expected[2], expected[3], sample_passed);
        if (!sample_passed) passed = 0;
    }
    return passed;
}

static int render_phase(const char *name, HWND window, UINT width, UINT height,
    ID3D11Device *device, ID3D11DeviceContext *context, IDXGISwapChain *swapchain,
    ID3D11VertexShader *vs, ID3D11PixelShader *ps) {
    ID3D11Texture2D *buffer = NULL, *readback = NULL;
    ID3D11RenderTargetView *view = NULL;
    D3D11_TEXTURE2D_DESC texture_desc;
    D3D11_VIEWPORT viewport = {0, 0, (FLOAT)width, (FLOAT)height, 0, 1};
    HRESULT hr;
    int result = 1;
    printf("phase=%s client=%ux%u\n", name, width, height);
    if (check_size(window, width, height)) goto cleanup;
    hr = IDXGISwapChain_GetBuffer(swapchain, 0, &IID_ID3D11Texture2D, (void **)&buffer);
    if (FAILED(hr)) { fail("get_buffer", hr); goto cleanup; }
    ID3D11Texture2D_GetDesc(buffer, &texture_desc);
    if (texture_desc.Width != width || texture_desc.Height != height ||
        texture_desc.Format != DXGI_FORMAT_R8G8B8A8_UNORM || texture_desc.SampleDesc.Count != 1) {
        fail("backbuffer_description", E_FAIL); goto cleanup;
    }
    hr = ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)buffer, NULL, &view);
    if (FAILED(hr)) { fail("create_rtv", hr); goto cleanup; }
    texture_desc.Usage = D3D11_USAGE_STAGING;
    texture_desc.BindFlags = 0;
    texture_desc.MiscFlags = 0;
    texture_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    hr = ID3D11Device_CreateTexture2D(device, &texture_desc, NULL, &readback);
    if (FAILED(hr)) { fail("create_readback", hr); goto cleanup; }
    ID3D11DeviceContext_RSSetViewports(context, 1, &viewport);
    ID3D11DeviceContext_IASetPrimitiveTopology(context, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11DeviceContext_VSSetShader(context, vs, NULL, 0);
    ID3D11DeviceContext_PSSetShader(context, ps, NULL, 0);

    for (unsigned frame = 0; frame < 24; ++frame) {
        if (!pump(window)) { fail("window_closed", E_ABORT); goto cleanup; }
        if (check_size(window, width, height)) goto cleanup;
        const FLOAT background[4] = {0.04f, 0.08f, 0.12f, 1.f};
        ID3D11DeviceContext_OMSetRenderTargets(context, 1, &view, NULL);
        ID3D11DeviceContext_ClearRenderTargetView(context, view, background);
        ID3D11DeviceContext_Draw(context, 3, 0);
        if (frame == 23) {
            D3D11_MAPPED_SUBRESOURCE mapped;
            ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)readback, (ID3D11Resource *)buffer);
            hr = ID3D11DeviceContext_Map(context, (ID3D11Resource *)readback, 0, D3D11_MAP_READ, 0, &mapped);
            if (FAILED(hr)) { fail("map_readback", hr); goto cleanup; }
            int pixels_ok = mapped.pData && mapped.RowPitch >= 4 * width && check_pixels(&mapped, width, height);
            ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)readback, 0);
            if (!pixels_ok) { fail("shader_pixel_mismatch", E_FAIL); goto cleanup; }
        }
        hr = IDXGISwapChain_Present(swapchain, 1, 0);
        /* An occluded swapchain is not a successful presentation observation. */
        if (hr != S_OK) { fail("present", hr); goto cleanup; }
        hr = ID3D11Device_GetDeviceRemovedReason(device);
        if (FAILED(hr)) { fail("device_removed", hr); goto cleanup; }
    }
    result = 0;
    printf("phase=%s pass=1 presented_frames=24\n", name);

cleanup:
    /* Drop context-held RTV/shader references before releasing the backbuffer.
       No deferred contexts, command lists, or mapped resources survive here. */
    ID3D11DeviceContext_ClearState(context);
    if (readback) ID3D11Texture2D_Release(readback);
    if (view) ID3D11RenderTargetView_Release(view);
    if (buffer) ID3D11Texture2D_Release(buffer);
    ID3D11DeviceContext_Flush(context);
    return result;
}

int main(void) {
    const DWORD style = WS_OVERLAPPEDWINDOW & ~(WS_THICKFRAME | WS_MAXIMIZEBOX);
    HINSTANCE instance = GetModuleHandleW(NULL);
    HMODULE d3d = NULL, compiler = NULL;
    HWND window = NULL;
    ID3D11Device *device = NULL;
    ID3D11DeviceContext *context = NULL;
    IDXGISwapChain *swapchain = NULL;
    IDXGIDevice *dxgi_device = NULL;
    IDXGIAdapter *adapter = NULL;
    IDXGIFactory *factory = NULL;
    ID3D11VertexShader *vs = NULL;
    ID3D11PixelShader *ps = NULL;
    ID3DBlob *vs_blob = NULL, *ps_blob = NULL, *errors = NULL;
    D3D_FEATURE_LEVEL requested = D3D_FEATURE_LEVEL_11_0, actual = 0;
    DXGI_SWAP_CHAIN_DESC desc = {0};
    WNDCLASSW cls = {0};
    RECT outer = {0, 0, 640, 360};
    HRESULT hr;
    int result = 1, registered = 0;
    setvbuf(stdout, NULL, _IONBF, 0);
    cls.lpfnWndProc = window_proc;
    cls.hInstance = instance;
    cls.lpszClassName = L"GameBridgeD3D11ResizeProbe";
    if (!RegisterClassW(&cls)) { fail("register_window", E_FAIL); goto cleanup; }
    registered = 1;
    if (!AdjustWindowRectEx(&outer, style, FALSE, 0)) { fail("adjust_initial_size", E_FAIL); goto cleanup; }
    window = CreateWindowExW(0, cls.lpszClassName,
        L"GameBridge resize test - closes automatically", style,
        CW_USEDEFAULT, CW_USEDEFAULT, outer.right - outer.left, outer.bottom - outer.top,
        NULL, NULL, instance, NULL);
    if (!window) { fail("create_window", E_FAIL); goto cleanup; }
    ShowWindow(window, SW_SHOW);
    if (!pump(window) || check_size(window, 640, 360)) goto cleanup;
    d3d = LoadLibraryW(L"d3d11.dll");
    compiler = LoadLibraryW(L"d3dcompiler_47.dll");
    if (!d3d || !compiler) { fail("load_d3d_libraries", E_FAIL); goto cleanup; }
    CreateDeviceAndSwapChain create = (CreateDeviceAndSwapChain)GetProcAddress(d3d, "D3D11CreateDeviceAndSwapChain");
    Compile compile = (Compile)GetProcAddress(compiler, "D3DCompile");
    if (!create || !compile) { fail("resolve_d3d_functions", E_FAIL); goto cleanup; }
    desc.BufferDesc.Width = 640;
    desc.BufferDesc.Height = 360;
    desc.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 1;
    desc.OutputWindow = window;
    desc.Windowed = TRUE;
    desc.SwapEffect = DXGI_SWAP_EFFECT_DISCARD;
    hr = create(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, &requested, 1,
        D3D11_SDK_VERSION, &desc, &swapchain, &device, &actual, &context);
    if (FAILED(hr)) { fail("create_device_and_swapchain", hr); goto cleanup; }
    if (actual != requested) { fail("feature_level_11_0", E_FAIL); goto cleanup; }
    printf("feature_level=0x%x\n", actual);
    hr = ID3D11Device_QueryInterface(device, &IID_IDXGIDevice, (void **)&dxgi_device);
    if (FAILED(hr)) { fail("query_dxgi_device", hr); goto cleanup; }
    hr = IDXGIDevice_GetAdapter(dxgi_device, &adapter);
    if (FAILED(hr)) { fail("get_adapter", hr); goto cleanup; }
    hr = IDXGIAdapter_GetParent(adapter, &IID_IDXGIFactory, (void **)&factory);
    if (FAILED(hr)) { fail("get_factory", hr); goto cleanup; }
    hr = compile(shader, strlen(shader), "gamebridge-resize-probe", NULL, NULL,
        "vs", "vs_5_0", 0, 0, &vs_blob, &errors);
    if (FAILED(hr)) { fail("compile_vs_5_0", hr); goto cleanup; }
    if (errors) { ID3D10Blob_Release(errors); errors = NULL; }
    hr = compile(shader, strlen(shader), "gamebridge-resize-probe", NULL, NULL,
        "ps", "ps_5_0", 0, 0, &ps_blob, &errors);
    if (FAILED(hr)) { fail("compile_ps_5_0", hr); goto cleanup; }
    if (errors) { ID3D10Blob_Release(errors); errors = NULL; }
    hr = ID3D11Device_CreateVertexShader(device, ID3D10Blob_GetBufferPointer(vs_blob),
        ID3D10Blob_GetBufferSize(vs_blob), NULL, &vs);
    if (FAILED(hr)) { fail("create_vs_5_0", hr); goto cleanup; }
    hr = ID3D11Device_CreatePixelShader(device, ID3D10Blob_GetBufferPointer(ps_blob),
        ID3D10Blob_GetBufferSize(ps_blob), NULL, &ps);
    if (FAILED(hr)) { fail("create_ps_5_0", hr); goto cleanup; }
    if (render_phase("initial", window, 640, 360, device, context, swapchain, vs, ps)) goto cleanup;

    outer = (RECT){0, 0, 800, 450};
    if (!AdjustWindowRectEx(&outer, style, FALSE, 0)) { fail("adjust_resized_size", E_FAIL); goto cleanup; }
    if (!SetWindowPos(window, NULL, 0, 0, outer.right - outer.left, outer.bottom - outer.top,
        SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE)) { fail("resize_window", E_FAIL); goto cleanup; }
    if (!pump(window) || check_size(window, 800, 450)) goto cleanup;
    /* render_phase has unbound and released every reference to buffer zero. */
    hr = IDXGISwapChain_ResizeBuffers(swapchain, 1, 800, 450, DXGI_FORMAT_R8G8B8A8_UNORM, 0);
    if (FAILED(hr)) { fail("resize_buffers", hr); goto cleanup; }
    if (render_phase("resized", window, 800, 450, device, context, swapchain, vs, ps)) goto cleanup;

    IDXGISwapChain_Release(swapchain);
    swapchain = NULL;
    ID3D11DeviceContext_Flush(context);
    if (!pump(window) || check_size(window, 800, 450)) goto cleanup;
    desc.BufferDesc.Width = 800;
    desc.BufferDesc.Height = 450;
    hr = IDXGIFactory_CreateSwapChain(factory, (IUnknown *)device, &desc, &swapchain);
    if (FAILED(hr)) { fail("recreate_swapchain", hr); goto cleanup; }
    if (render_phase("recreated", window, 800, 450, device, context, swapchain, vs, ps)) goto cleanup;
    result = 0;

cleanup:
    if (context) { ID3D11DeviceContext_ClearState(context); ID3D11DeviceContext_Flush(context); }
    if (errors) ID3D10Blob_Release(errors);
    if (ps_blob) ID3D10Blob_Release(ps_blob);
    if (vs_blob) ID3D10Blob_Release(vs_blob);
    if (ps) ID3D11PixelShader_Release(ps);
    if (vs) ID3D11VertexShader_Release(vs);
    if (swapchain) IDXGISwapChain_Release(swapchain);
    if (factory) IDXGIFactory_Release(factory);
    if (adapter) IDXGIAdapter_Release(adapter);
    if (dxgi_device) IDXGIDevice_Release(dxgi_device);
    if (device) {
        hr = ID3D11Device_GetDeviceRemovedReason(device);
        if (FAILED(hr)) result = fail("final_device_removed", hr);
    }
    if (context) ID3D11DeviceContext_Release(context);
    if (device) ID3D11Device_Release(device);
    if (window && !DestroyWindow(window)) result = fail("destroy_window", E_FAIL);
    if (compiler) FreeLibrary(compiler);
    if (d3d) FreeLibrary(d3d);
    if (registered && !UnregisterClassW(cls.lpszClassName, instance)) result = fail("unregister_window", E_FAIL);
    printf("resize_recreation_probe=%s\n", result ? "fail" : "pass");
    return result;
}
