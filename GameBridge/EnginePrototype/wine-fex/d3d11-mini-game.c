/* Account-free rotating triangle and Present cadence check.
 * Build with x86_64-w64-mingw32-clang -O2 -Wall -Wextra -Werror
 * d3d11-mini-game.c -o d3d11-mini-game.exe -ld3d11 -ldxguid -luser32
 */
#define COBJMACROS
#include <windows.h>
#include <d3d11.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include "shaders.h"

enum { WIDTH = 640, HEIGHT = 480, SAMPLES = 1024 };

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
    ID3D11RenderTargetView *target = NULL;
    ID3D11VertexShader *vs = NULL;
    ID3D11PixelShader *ps = NULL;
    ID3D11InputLayout *layout = NULL;
    ID3D11Buffer *buffer = NULL;
    int status = 1;
    HRESULT hr;
    DXGI_SWAP_CHAIN_DESC swap_desc = {
        .BufferDesc = {.Width = WIDTH, .Height = HEIGHT, .Format = DXGI_FORMAT_R8G8B8A8_UNORM},
        .SampleDesc = {.Count = 1}, .BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT,
        .BufferCount = 2, .OutputWindow = window, .Windowed = TRUE,
        .SwapEffect = DXGI_SWAP_EFFECT_DISCARD};
    D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0;
    CHECK(D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0,
        &level, 1, D3D11_SDK_VERSION, &swap_desc, &swap, &device, NULL, &context));
    CHECK(IDXGISwapChain_GetBuffer(swap, 0, &IID_ID3D11Texture2D, (void **)&back));
    CHECK(ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)back, NULL, &target));
    CHECK(ID3D11Device_CreateVertexShader(device, triangle_vs_dxbc, triangle_vs_dxbc_size, NULL, &vs));
    CHECK(ID3D11Device_CreatePixelShader(device, triangle_ps_dxbc, triangle_ps_dxbc_size, NULL, &ps));
    D3D11_INPUT_ELEMENT_DESC input[] = {
        {"POS", 0, DXGI_FORMAT_R32G32_FLOAT, 0, 0, D3D11_INPUT_PER_VERTEX_DATA, 0},
        {"COL", 0, DXGI_FORMAT_R32G32B32A32_FLOAT, 0, 8, D3D11_INPUT_PER_VERTEX_DATA, 0}};
    CHECK(ID3D11Device_CreateInputLayout(device, input, 2, triangle_vs_dxbc,
                                        triangle_vs_dxbc_size, &layout));
    float vertices[3][6] = {{0, 0, 1, .2f, .3f, 1}, {0, 0, .3f, 1, .4f, 1}, {0, 0, .2f, .6f, 1, 1}};
    D3D11_BUFFER_DESC buffer_desc = {.ByteWidth = sizeof(vertices), .Usage = D3D11_USAGE_DEFAULT,
                                     .BindFlags = D3D11_BIND_VERTEX_BUFFER};
    CHECK(ID3D11Device_CreateBuffer(device, &buffer_desc, NULL, &buffer));
    D3D11_VIEWPORT viewport = {0, 0, WIDTH, HEIGHT, 0, 1};
    UINT stride = sizeof(vertices[0]), offset = 0;
    ID3D11DeviceContext_IASetInputLayout(context, layout);
    ID3D11DeviceContext_IASetVertexBuffers(context, 0, 1, &buffer, &stride, &offset);
    ID3D11DeviceContext_IASetPrimitiveTopology(context, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11DeviceContext_VSSetShader(context, vs, NULL, 0);
    ID3D11DeviceContext_PSSetShader(context, ps, NULL, 0);
    ID3D11DeviceContext_RSSetViewports(context, 1, &viewport);
    ShowWindow(window, SW_SHOW);

    LARGE_INTEGER frequency, start, previous, now;
    if (!QueryPerformanceFrequency(&frequency) || !QueryPerformanceCounter(&start)) goto cleanup;
    previous = start;
    unsigned count = 0, reports = 0;
    double samples[SAMPLES], total = 0, angle = 0, seconds = 1.0 / 60;
    const float background[] = {.025f, .04f, .08f, 1};
    SetWindowTextA(window, "GameBridge D3D11 | Arrows rotate | Esc exits");
    for (;;) {
        MSG message;
        while (PeekMessageA(&message, NULL, 0, 0, PM_REMOVE)) {
            if (message.message == WM_QUIT) {
                status = 0;
                goto cleanup;
            }
            TranslateMessage(&message);
            DispatchMessageA(&message);
        }
        QueryPerformanceCounter(&now);
        if ((now.QuadPart - start.QuadPart) / (double)frequency.QuadPart >= 15.0) break;
        double direction = 1;
        if (GetForegroundWindow() == window) {
            if (GetAsyncKeyState(VK_LEFT) < 0) direction = -3;
            if (GetAsyncKeyState(VK_RIGHT) < 0) direction = 3;
        }
        angle += direction * fmin(seconds, .1);
        for (unsigned index = 0; index < 3; ++index) {
            double phase = angle - index * 2.094395102393195;
            vertices[index][0] = .45f * (float)cos(phase);
            vertices[index][1] = .60f * (float)sin(phase);
        }
        ID3D11DeviceContext_UpdateSubresource(context, (ID3D11Resource *)buffer, 0, NULL, vertices, 0, 0);
        ID3D11DeviceContext_OMSetRenderTargets(context, 1, &target, NULL);
        ID3D11DeviceContext_ClearRenderTargetView(context, target, background);
        ID3D11DeviceContext_Draw(context, 3, 0);
        CHECK(IDXGISwapChain_Present(swap, 1, 0));
        QueryPerformanceCounter(&now);
        if (hr == DXGI_STATUS_OCCLUDED || IsIconic(window)) {
            Sleep(50);
            QueryPerformanceCounter(&previous);
            count = 0;
            total = 0;
            continue;
        }
        double ms = (now.QuadPart - previous.QuadPart) * 1000.0 / frequency.QuadPart;
        previous = now;
        seconds = ms / 1000;
        samples[count++] = ms;
        total += ms;
        if (total >= 1000 || count == SAMPLES) {
            qsort(samples, count, sizeof(samples[0]), compare_samples);
            char title[160];
            snprintf(title, sizeof(title), "GameBridge D3D11 | %.1f FPS | P99 %.2f ms | Arrows / Esc",
                     count * 1000.0 / total, samples[(99 * count + 99) / 100 - 1]);
            puts(title);
            fflush(stdout);
            SetWindowTextA(window, title);
            ++reports;
            count = 0;
            total = 0;
        }
    }
    status = reports == 0;
cleanup:
    if (context) ID3D11DeviceContext_ClearState(context);
    RELEASE(ID3D11Buffer, buffer);
    RELEASE(ID3D11InputLayout, layout);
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
