/* A fixed-function Direct3D draw with no shader compiler, game or external data.
 * Only the test's own back buffer is read, before it is presented. */
#define WIN32_LEAN_AND_MEAN
#define COBJMACROS
#include <windows.h>
#include <stdio.h>

#ifdef GB_DX8
#include <d3d8.h>
#define API "dx8"
#define DEVICE(fn) IDirect3DDevice8_##fn
#define SURFACE(fn) IDirect3DSurface8_##fn
#define D3D(fn) IDirect3D8_##fn
typedef IDirect3DDevice8 Device;
typedef IDirect3DSurface8 Surface;
#else
#include <d3d9.h>
#define API "dx9"
#define DEVICE(fn) IDirect3DDevice9_##fn
#define SURFACE(fn) IDirect3DSurface9_##fn
#define D3D(fn) IDirect3D9_##fn
typedef IDirect3DDevice9 Device;
typedef IDirect3DSurface9 Surface;
#endif

#define CHECK(expr) do { HRESULT status = (expr); if (status != D3D_OK) { \
    fprintf(stderr, "CHECK_FAILED line=%d hr=0x%08lx\n", __LINE__, (unsigned long)status); return 1; } } while (0)

enum { WIDTH = 96, HEIGHT = 64, FRAMES = 4 };
typedef struct { float x, y, z, rhw; DWORD color; } Vertex;

int main(void) {
    HWND window = CreateWindowA("STATIC", "GameBridge " API, WS_OVERLAPPEDWINDOW,
        CW_USEDEFAULT, CW_USEDEFAULT, 320, 240, NULL, NULL, GetModuleHandleA(NULL), NULL);
    if (!window) return 1;
    ShowWindow(window, SW_SHOWNOACTIVATE);
    UpdateWindow(window);
#ifdef GB_DX8
    IDirect3D8 *api = Direct3DCreate8(D3D_SDK_VERSION);
#else
    IDirect3D9 *api = Direct3DCreate9(D3D_SDK_VERSION);
#endif
    if (!api) return 1;
    D3DDISPLAYMODE mode;
    CHECK(D3D(GetAdapterDisplayMode)(api, D3DADAPTER_DEFAULT, &mode));
    if (mode.Format != D3DFMT_X8R8G8B8 && mode.Format != D3DFMT_A8R8G8B8) {
        fprintf(stderr, "DISPLAY_FORMAT_UNSUPPORTED\n");
        return 1;
    }
    D3DPRESENT_PARAMETERS p = {0};
    p.Windowed = TRUE;
    p.SwapEffect = D3DSWAPEFFECT_DISCARD;
    p.hDeviceWindow = window;
    p.BackBufferWidth = WIDTH;
    p.BackBufferHeight = HEIGHT;
    p.BackBufferFormat = mode.Format;
    Device *device = NULL;
    CHECK(D3D(CreateDevice)(api, 0, D3DDEVTYPE_HAL, window, D3DCREATE_HARDWARE_VERTEXPROCESSING, &p, &device));
    Surface *copy = NULL;
    const DWORD format = D3DFVF_XYZRHW | D3DFVF_DIFFUSE;
#ifdef GB_DX8
    CHECK(DEVICE(CreateImageSurface)(device, WIDTH, HEIGHT, mode.Format, &copy));
    CHECK(DEVICE(SetVertexShader)(device, format));
#else
    CHECK(DEVICE(CreateOffscreenPlainSurface)(device, WIDTH, HEIGHT, mode.Format, D3DPOOL_SYSTEMMEM, &copy, NULL));
    CHECK(DEVICE(SetFVF)(device, format));
#endif
    CHECK(DEVICE(SetRenderState)(device, D3DRS_LIGHTING, FALSE));
    CHECK(DEVICE(SetRenderState)(device, D3DRS_CULLMODE, D3DCULL_NONE));
    CHECK(DEVICE(SetTextureStageState)(device, 0, D3DTSS_COLOROP, D3DTOP_SELECTARG1));
    CHECK(DEVICE(SetTextureStageState)(device, 0, D3DTSS_COLORARG1, D3DTA_DIFFUSE));
    for (int frame = 0; frame < FRAMES; ++frame) {
        MSG message;
        while (PeekMessageA(&message, NULL, 0, 0, PM_REMOVE)) {
            if (message.message == WM_QUIT) return 1;
            TranslateMessage(&message);
            DispatchMessageA(&message);
        }
        if (!IsWindow(window)) return 1;
        const int left = 8 + frame * 16;
        const DWORD background = 0xff123456, color = 0xffe04020 + frame * 0x2000;
        float x = left - 0.5f;
        const Vertex quad[] = {
            {x,       15.5f, 0, 1, color}, {x + 32, 15.5f, 0, 1, color},
            {x,       47.5f, 0, 1, color}, {x + 32, 47.5f, 0, 1, color}
        };
        CHECK(DEVICE(Clear)(device, 0, NULL, D3DCLEAR_TARGET, background, 1, 0));
        CHECK(DEVICE(BeginScene)(device));
        CHECK(DEVICE(DrawPrimitiveUP)(device, D3DPT_TRIANGLESTRIP, 2, quad, sizeof(Vertex)));
        CHECK(DEVICE(EndScene)(device));
        Surface *back = NULL;
#ifdef GB_DX8
        CHECK(DEVICE(GetBackBuffer)(device, 0, D3DBACKBUFFER_TYPE_MONO, &back));
        CHECK(DEVICE(CopyRects)(device, back, NULL, 0, copy, NULL));
#else
        CHECK(DEVICE(GetBackBuffer)(device, 0, 0, D3DBACKBUFFER_TYPE_MONO, &back));
        CHECK(DEVICE(GetRenderTargetData)(device, back, copy));
#endif
        SURFACE(Release)(back);
        D3DLOCKED_RECT read;
        CHECK(SURFACE(LockRect)(copy, &read, NULL, D3DLOCK_READONLY));
        if (!read.pBits || read.Pitch < WIDTH * 4) return 1;
        for (int row = 0; row < HEIGHT; ++row) {
            const DWORD *pixels = (const DWORD *)((BYTE *)read.pBits + row * read.Pitch);
            for (int col = 0; col < WIDTH; ++col) {
                int inside = col >= left && col < left + 32 && row >= 16 && row < 48;
                DWORD expected = inside ? color : background;
                if ((pixels[col] ^ expected) & 0xffffff) {
                    fprintf(stderr, "SCENE_MISMATCH frame=%d x=%d y=%d expected=%08lx actual=%08lx\n",
                        frame, col, row, expected, pixels[col]);
                    return 1;
                }
            }
        }
        CHECK(SURFACE(UnlockRect)(copy));
        CHECK(DEVICE(Present)(device, NULL, NULL, NULL, NULL));
    }
    SURFACE(Release)(copy);
    DEVICE(Release)(device);
    D3D(Release)(api);
    DestroyWindow(window);
    printf("PASS present " API " bits=%u frames=%d pixels=%d\n", (unsigned)(sizeof(void *) * 8),
        FRAMES, WIDTH * HEIGHT * FRAMES);
    return 0;
}
