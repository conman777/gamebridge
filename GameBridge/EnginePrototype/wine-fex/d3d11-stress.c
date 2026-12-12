/* Account-free 1280x720 D3D11 SM5 instancing and frame-time probe. */
#define COBJMACROS
#include <windows.h>
#include <d3d11.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <d3dcompiler.h>

static const char shader[] =
    "cbuffer Uniforms : register(b0) { float4 clock; };"
    "struct V { float4 p : SV_Position; float3 color : COLOR; };"
    "V vs(uint v : SV_VertexID, uint i : SV_InstanceID) {"
    " uint corner = (v % 6 == 0 || v % 6 == 3) ? 0 : ((v % 6 == 1) ? 1 : ((v % 6 == 5) ? 3 : 2));"
    " float u = (corner == 1 || corner == 2) ? 1 : -1;"
    " float w = (corner >= 2) ? 1 : -1;"
    " uint face = v / 6; float side = (face % 2) ? 1 : -1;"
    " float3 p = face < 2 ? float3(side,u,w) : (face < 4 ? float3(u,side,w) : float3(u,w,side));"
    " float a = clock.x * (0.8 + (i % 7)*0.14) + i * 0.2;"
    " float c = cos(a), s = sin(a);"
    " p.xz = float2(c*p.x-s*p.z, s*p.x+c*p.z);"
    " p.yz = float2(0.8*p.y-0.6*p.z,0.6*p.y+0.8*p.z);"
    " float z = 1 + p.z * 0.14;"
    " float2 center = float2((i%24)-11.5,(i/24)-7.5) * float2(0.079,0.11);"
    " V o; o.p=float4(center*z + p.xy*float2(0.032,0.056),z*0.5+p.z*0.12,z);"
    " o.color=(0.36+0.1*face)*float3(0.3+0.7*frac(i*0.21),0.45+0.55*frac(i*0.33),0.8+0.2*sin(a));"
    " return o; }"
#if defined(GB_PRESENT_CHECK)
    "float4 ps(V v) : SV_Target { return float4(v.color.r,clock.y,v.color.b,1); }";
#else
    "float4 ps(V v) : SV_Target { return float4(v.color,1); }";
#endif

static HRESULT compile_shader(const char *entry, const char *profile, ID3DBlob **blob)
{
    ID3DBlob *errors = NULL;
    HRESULT result = D3DCompile(shader, sizeof(shader)-1, NULL, NULL, NULL, entry, profile,
                               D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, blob, &errors);
    if (errors) {
        fprintf(stderr, "%s\n", (const char *)ID3D10Blob_GetBufferPointer(errors));
        ID3D10Blob_Release(errors);
    }
    return result;
}

#if defined(GB_PRESENT_CHECK)
/* A short correctness probe for hosted Macs, independent of the timing run.
 * A successful Present by itself could show a black or stale frame. Read the
 * back buffer before presenting and require both background and moving geometry. */
enum { WIDTH = 320, HEIGHT = 180, SAMPLES = 4, INSTANCES = 384 };

static HRESULT check_scene(ID3D11DeviceContext *context, ID3D11Texture2D *back,
                           ID3D11Texture2D *readback, ID3D11Query *ready, DWORD signatures[], unsigned frame)
{
    D3D11_MAPPED_SUBRESOURCE map = {0};
    ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)readback, (ID3D11Resource *)back);
    /* Use the API's completion event as a second check on staging visibility.
     * This wait belongs only in the pixel test, never in the timing workload. */
    ID3D11DeviceContext_End(context, (ID3D11Asynchronous *)ready);
    ID3D11DeviceContext_Flush(context);
    ULONGLONG deadline = GetTickCount64() + 4000;
    BOOL completed = FALSE;
    while (!completed) {
        HRESULT status = ID3D11DeviceContext_GetData(context, (ID3D11Asynchronous *)ready,
            &completed, sizeof(completed), D3D11_ASYNC_GETDATA_DONOTFLUSH);
        if (FAILED(status)) return status;
        if (status == S_OK && completed) break;
        if (GetTickCount64() >= deadline) {
            fprintf(stderr, "GPU_TIMEOUT frame=%u\n", frame);
            return DXGI_ERROR_DEVICE_HUNG;
        }
        Sleep(1);
    }
    HRESULT hr = ID3D11DeviceContext_Map(context, (ID3D11Resource *)readback, 0, D3D11_MAP_READ, 0, &map);
    if (FAILED(hr)) return hr;
    DWORD hash = 2166136261u;
    unsigned filled = 0, background = 0, stale = 0;
    int green = (int)((frame + 1) * 255 / 4);
    if (map.pData && map.RowPitch >= WIDTH * 4) {
        for (unsigned y = 0; y < HEIGHT; ++y) {
            const BYTE *p = (const BYTE *)map.pData + y * map.RowPitch;
            for (unsigned x = 0; x < WIDTH; ++x, p += 4) {
                if (p[2] >= 44 && p[3] == 255) {
                    ++filled;
                    if (abs((int)p[1] - green) > 1) ++stale;
                }
                if (p[0] >= 5 && p[0] <= 8 && p[1] >= 9 && p[1] <= 12 &&
                    p[2] >= 19 && p[2] <= 22 && p[3] == 255) ++background;
                hash = (hash ^ p[2]) * 16777619u;
            }
        }
    }
    ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)readback, 0);
    BOOL repeated = FALSE;
    for (unsigned i = 0; i < frame; ++i) if (hash == signatures[i]) repeated = TRUE;
    fprintf(stderr, "SCENE frame=%u geometry=%u clear=%u signature=%08lx\n", frame, filled, background, hash);
    /* The Windows WARP reference and Metal agree on the coverage of all
     * 384 instances. Allow 1% for rasterization differences across GPUs.
     * A cropped or partially blank image must not pass just because it moved. */
    static const unsigned reference[SAMPLES] = {47921, 47918, 47879, 47794};
    const unsigned tolerance = WIDTH * HEIGHT / 100;
    if (filled + background != WIDTH * HEIGHT || filled + tolerance < reference[frame] ||
        filled > reference[frame] + tolerance || repeated || stale) {
        fprintf(stderr, "SCENE_MISMATCH geometry=%u clear=%u unchanged=%u stale=%u\n", filled, background, repeated, stale);
        return E_FAIL;
    }
    signatures[frame] = hash;
    return S_OK;
}
#else
enum { WIDTH = 1280, HEIGHT = 720, SAMPLES = 200000, INSTANCES = 384 };
#endif

static LRESULT CALLBACK window_proc(HWND window, UINT message, WPARAM key, LPARAM data)
{
    if (message == WM_CLOSE || (message == WM_KEYDOWN && key == VK_ESCAPE)) {
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcA(window, message, key, data);
}

static int compare_samples(const void *a, const void *b)
{
    double lhs = *(const double *)a, rhs = *(const double *)b;
    return (lhs > rhs) - (lhs < rhs);
}

#define CHECK(call) do { hr = (call); if (FAILED(hr)) { \
    fprintf(stderr, "%s failed: 0x%08lx\n", #call, (unsigned long)hr); \
    goto cleanup; } } while (0)
#define RELEASE(type, object) do { if (object) type##_Release(object); } while (0)

int main(void)
{
    HINSTANCE instance = GetModuleHandleA(NULL);
    WNDCLASSA wc = {.lpfnWndProc = window_proc, .hInstance = instance,
                    .lpszClassName = "GameBridgeD3D11MiniGame"};
    DWORD style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX;
    RECT bounds = {0, 0, WIDTH, HEIGHT};
    if (!RegisterClassA(&wc) || !AdjustWindowRect(&bounds, style, FALSE)) return 1;
    HWND window = CreateWindowA(wc.lpszClassName, "GameBridge D3D11", style,
        CW_USEDEFAULT, CW_USEDEFAULT, bounds.right - bounds.left, bounds.bottom - bounds.top,
        NULL, NULL, instance, NULL);
    if (!window) return 1;

    ID3D11Device *device = NULL;
    ID3D11DeviceContext *context = NULL;
    IDXGISwapChain *swap = NULL;
    ID3D11Texture2D *back = NULL;
#if defined(GB_PRESENT_CHECK)
    ID3D11Texture2D *readback = NULL;
    ID3D11Query *ready = NULL;
    DWORD signatures[SAMPLES] = {0};
#endif
    ID3D11RenderTargetView *target = NULL;
    ID3D11VertexShader *vs = NULL;
    ID3D11PixelShader *ps = NULL;
    ID3DBlob *vs_code = NULL, *ps_code = NULL;
    ID3D11Texture2D *depth = NULL;
    ID3D11DepthStencilView *depth_view = NULL;
    ID3D11RasterizerState *raster = NULL;
    ID3D11Buffer *buffer = NULL;
    int status = 1;
    HRESULT hr;
    DXGI_SWAP_CHAIN_DESC swap_desc = {
        .BufferDesc = {.Width = WIDTH, .Height = HEIGHT, .Format = DXGI_FORMAT_R8G8B8A8_UNORM},
        .SampleDesc = {.Count = 1}, .BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT,
        .BufferCount = 2, .OutputWindow = window, .Windowed = TRUE,
        .SwapEffect = DXGI_SWAP_EFFECT_DISCARD};
    D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0;
#if defined(GB_WARP_REFERENCE) && defined(GB_PRESENT_CHECK)
    const D3D_DRIVER_TYPE driver = D3D_DRIVER_TYPE_WARP;
#else
    const D3D_DRIVER_TYPE driver = D3D_DRIVER_TYPE_HARDWARE;
#endif
    CHECK(D3D11CreateDeviceAndSwapChain(NULL, driver, NULL, 0,
        &level, 1, D3D11_SDK_VERSION, &swap_desc, &swap, &device, NULL, &context));
    CHECK(IDXGISwapChain_GetBuffer(swap, 0, &IID_ID3D11Texture2D, (void **)&back));
    CHECK(ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)back, NULL, &target));
#if defined(GB_PRESENT_CHECK)
    D3D11_TEXTURE2D_DESC readback_desc = {0};
    ID3D11Texture2D_GetDesc(back, &readback_desc);
    readback_desc.Usage = D3D11_USAGE_STAGING;
    readback_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    readback_desc.BindFlags = readback_desc.MiscFlags = 0;
    CHECK(ID3D11Device_CreateTexture2D(device, &readback_desc, NULL, &readback));
    D3D11_QUERY_DESC query = {.Query = D3D11_QUERY_EVENT};
    CHECK(ID3D11Device_CreateQuery(device, &query, &ready));
#endif
    CHECK(compile_shader("vs", "vs_5_0", &vs_code));
    CHECK(compile_shader("ps", "ps_5_0", &ps_code));
    CHECK(ID3D11Device_CreateVertexShader(device, ID3D10Blob_GetBufferPointer(vs_code),
          ID3D10Blob_GetBufferSize(vs_code), NULL, &vs));
    CHECK(ID3D11Device_CreatePixelShader(device, ID3D10Blob_GetBufferPointer(ps_code),
          ID3D10Blob_GetBufferSize(ps_code), NULL, &ps));
    D3D11_TEXTURE2D_DESC depth_desc = {
        .Width = WIDTH, .Height = HEIGHT, .MipLevels = 1, .ArraySize = 1,
        .Format = DXGI_FORMAT_D24_UNORM_S8_UINT, .SampleDesc = {.Count = 1},
        .BindFlags = D3D11_BIND_DEPTH_STENCIL};
    CHECK(ID3D11Device_CreateTexture2D(device, &depth_desc, NULL, &depth));
    CHECK(ID3D11Device_CreateDepthStencilView(device, (ID3D11Resource *)depth, NULL, &depth_view));
    D3D11_RASTERIZER_DESC raster_desc = {.FillMode = D3D11_FILL_SOLID,
        .CullMode = D3D11_CULL_NONE, .DepthClipEnable = TRUE};
    CHECK(ID3D11Device_CreateRasterizerState(device, &raster_desc, &raster));
    ID3D11DeviceContext_RSSetState(context, raster);
    D3D11_BUFFER_DESC buffer_desc = {.ByteWidth = 16, .Usage = D3D11_USAGE_DYNAMIC,
        .BindFlags = D3D11_BIND_CONSTANT_BUFFER, .CPUAccessFlags = D3D11_CPU_ACCESS_WRITE};
    CHECK(ID3D11Device_CreateBuffer(device, &buffer_desc, NULL, &buffer));
    ID3D11DeviceContext_VSSetConstantBuffers(context, 0, 1, &buffer);
#if defined(GB_PRESENT_CHECK)
    ID3D11DeviceContext_PSSetConstantBuffers(context, 0, 1, &buffer);
#endif
    D3D11_VIEWPORT viewport = {0, 0, WIDTH, HEIGHT, 0, 1};
    ID3D11DeviceContext_IASetPrimitiveTopology(context, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11DeviceContext_VSSetShader(context, vs, NULL, 0);
    ID3D11DeviceContext_PSSetShader(context, ps, NULL, 0);
    ID3D11DeviceContext_RSSetViewports(context, 1, &viewport);
    ShowWindow(window, SW_SHOW);

    LARGE_INTEGER frequency, start, previous, now;
    if (!QueryPerformanceFrequency(&frequency) || !QueryPerformanceCounter(&start)) goto cleanup;
    previous = start;
    unsigned count = 0, over33 = 0, over50 = 0;
    static double samples[SAMPLES];
    double total = 0;
    const float background[] = {.025f, .04f, .08f, 1};
#if defined(GB_PRESENT_CHECK)
    SetWindowTextA(window, "GameBridge DirectX 11 check");
#else
    SetWindowTextA(window, "GameBridge D3D11 stress | 384 animated cubes");
#endif
    while (count < SAMPLES) {
        MSG message;
        while (PeekMessageA(&message, NULL, 0, 0, PM_REMOVE)) {
            if (message.message == WM_QUIT) goto cleanup;
            TranslateMessage(&message);
            DispatchMessageA(&message);
        }
        QueryPerformanceCounter(&now);
        double elapsed = (now.QuadPart - start.QuadPart) / (double)frequency.QuadPart;
#if defined(GB_PRESENT_CHECK)
        if (elapsed >= 20.0) goto cleanup;
        elapsed = 0.25 * count;
#else
        if (elapsed >= 23.0) break;
#endif
        D3D11_MAPPED_SUBRESOURCE mapped;
        CHECK(ID3D11DeviceContext_Map(context, (ID3D11Resource *)buffer, 0,
                                      D3D11_MAP_WRITE_DISCARD, 0, &mapped));
        float uniform[4] = {(float)elapsed, 0, 0, 0};
#if defined(GB_PRESENT_CHECK)
        /* A per-frame pixel value catches stale fragment constants even
         * when the vertex stage and background are updating normally. */
        uniform[1] = (count + 1) * 0.25f;
#endif
        memcpy(mapped.pData, uniform, sizeof(uniform));
        ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)buffer, 0);
        ID3D11DeviceContext_OMSetRenderTargets(context, 1, &target, depth_view);
        ID3D11DeviceContext_ClearRenderTargetView(context, target, background);
        ID3D11DeviceContext_ClearDepthStencilView(context, depth_view, D3D11_CLEAR_DEPTH, 1, 0);
        ID3D11DeviceContext_DrawInstanced(context, 36, INSTANCES, 0, 0);
#if defined(GB_PRESENT_CHECK)
        CHECK(check_scene(context, back, readback, ready, signatures, count));
        CHECK(IDXGISwapChain_Present(swap, 1, 0));
        if (hr != S_OK || IsIconic(window)) goto cleanup;
        ++count;
#else
        CHECK(IDXGISwapChain_Present(swap, 0, 0));
        QueryPerformanceCounter(&now);
        double ms = (now.QuadPart - previous.QuadPart) * 1000.0 / frequency.QuadPart;
        previous = now;
        if (elapsed < 3.0 || hr == DXGI_STATUS_OCCLUDED || IsIconic(window)) continue;
        if (!count) { puts("STRESS_PRESENTING"); fflush(stdout); }
        samples[count++] = ms;
        total += ms;
        over33 += ms > 33.0;
        over50 += ms > 50.0;
#endif
    }
#if defined(GB_PRESENT_CHECK)
    if (count != SAMPLES) goto cleanup;
    printf("PASS present dx11 bits=%u frames=%u\n", (unsigned)(sizeof(void *) * 8), count);
#else
    if (!count) goto cleanup;
    qsort(samples, count, sizeof(samples[0]), compare_samples);
    double p95 = samples[(95 * count + 99) / 100 - 1];
    double p99 = samples[(99 * count + 99) / 100 - 1];
    printf("STRESS frames=%u fps=%.2f p1_fps=%.2f p95_ms=%.3f p99_ms=%.3f over33=%u over50=%u\n",
           count, count * 1000 / total, 1000 / p99, p95, p99, over33, over50);
#endif
    status = 0;
cleanup:
#if defined(GB_PRESENT_CHECK)
    RELEASE(ID3D11Query, ready);
    RELEASE(ID3D11Texture2D, readback);
#endif
    if (context) ID3D11DeviceContext_ClearState(context);
    RELEASE(ID3D11Buffer, buffer);
    RELEASE(ID3D11RasterizerState, raster);
    RELEASE(ID3D11DepthStencilView, depth_view);
    RELEASE(ID3D11Texture2D, depth);
    RELEASE(ID3D10Blob, ps_code);
    RELEASE(ID3D10Blob, vs_code);
    RELEASE(ID3D11PixelShader, ps);
    RELEASE(ID3D11VertexShader, vs);
    RELEASE(ID3D11RenderTargetView, target);
    RELEASE(ID3D11Texture2D, back);
    RELEASE(IDXGISwapChain, swap);
    RELEASE(ID3D11DeviceContext, context);
    RELEASE(ID3D11Device, device);
    DestroyWindow(window);
    return status;
}
