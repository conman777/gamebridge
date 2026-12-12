/* DirectDraw 7 in a normal window. The pixel comparison reads a private
 * offscreen surface only. The primary surface is used solely for output. */
#define WIN32_LEAN_AND_MEAN
#define COBJMACROS
#define DIRECTDRAW_VERSION 0x0700
#include <windows.h>
#include <ddraw.h>
#include <stdio.h>

#define CHECK(expr) do { HRESULT status = (expr); if (status != DD_OK) { \
    fprintf(stderr, "CHECK_FAILED line=%d hr=0x%08lx\n", __LINE__, (unsigned long)status); return 1; } } while (0)

enum { WIDTH = 96, HEIGHT = 64, SPRITE_SIZE = 24, FRAMES = 4 };

static HRESULT canvas(IDirectDraw7 *api, int width, int height, IDirectDrawSurface7 **surface) {
    DDSURFACEDESC2 d = {0};
    d.dwSize = sizeof(d);
    d.dwFlags = DDSD_CAPS | DDSD_WIDTH | DDSD_HEIGHT | DDSD_PIXELFORMAT;
    d.dwWidth = width;
    d.dwHeight = height;
    d.ddsCaps.dwCaps = DDSCAPS_OFFSCREENPLAIN | DDSCAPS_SYSTEMMEMORY;
    d.ddpfPixelFormat.dwSize = sizeof(DDPIXELFORMAT);
    d.ddpfPixelFormat.dwFlags = DDPF_RGB;
    d.ddpfPixelFormat.dwRGBBitCount = 32;
    d.ddpfPixelFormat.dwRBitMask = 0xff0000;
    d.ddpfPixelFormat.dwGBitMask = 0xff00;
    d.ddpfPixelFormat.dwBBitMask = 0xff;
    return IDirectDraw7_CreateSurface(api, &d, surface, NULL);
}

int main(void) {
    HWND window = CreateWindowA("STATIC", "GameBridge DirectDraw", WS_OVERLAPPEDWINDOW,
        CW_USEDEFAULT, CW_USEDEFAULT, 320, 240, NULL, NULL, GetModuleHandleA(NULL), NULL);
    if (!window) return 1;
    ShowWindow(window, SW_SHOWNOACTIVATE);
    UpdateWindow(window);
    IDirectDraw7 *api = NULL;
    CHECK(DirectDrawCreateEx(NULL, (void **)&api, &IID_IDirectDraw7, NULL));
    CHECK(IDirectDraw7_SetCooperativeLevel(api, window, DDSCL_NORMAL));
    IDirectDrawSurface7 *screen = NULL, *back = NULL, *sprite = NULL;
    IDirectDrawClipper *clip = NULL;
    DDSURFACEDESC2 d = {0};
    d.dwSize = sizeof(d);
    d.dwFlags = DDSD_CAPS;
    d.ddsCaps.dwCaps = DDSCAPS_PRIMARYSURFACE;
    CHECK(IDirectDraw7_CreateSurface(api, &d, &screen, NULL));
    CHECK(IDirectDraw7_CreateClipper(api, 0, &clip, NULL));
    CHECK(IDirectDrawClipper_SetHWnd(clip, 0, window));
    CHECK(IDirectDrawSurface7_SetClipper(screen, clip));
    CHECK(canvas(api, WIDTH, HEIGHT, &back));
    CHECK(canvas(api, SPRITE_SIZE, SPRITE_SIZE, &sprite));
    DDCOLORKEY key = {0xff00ff, 0xff00ff};
    CHECK(IDirectDrawSurface7_SetColorKey(sprite, DDCKEY_SRCBLT, &key));
    const DWORD ink = 0xe09020;
    DDSURFACEDESC2 lock = {0};
    lock.dwSize = sizeof(lock);
    CHECK(IDirectDrawSurface7_Lock(sprite, NULL, &lock, DDLOCK_WAIT | DDLOCK_WRITEONLY, NULL));
    if (!lock.lpSurface || lock.lPitch < SPRITE_SIZE * 4) return 1;
    for (int row = 0; row < SPRITE_SIZE; ++row) {
        DWORD *pixels = (DWORD *)((BYTE *)lock.lpSurface + row * lock.lPitch);
        for (int x = 0; x < SPRITE_SIZE; ++x) pixels[x] = x < row ? ink : key.dwColorSpaceLowValue;
    }
    CHECK(IDirectDrawSurface7_Unlock(sprite, NULL));
    for (int frame = 0; frame < FRAMES; ++frame) {
        MSG message;
        while (PeekMessageA(&message, NULL, 0, 0, PM_REMOVE)) {
            if (message.message == WM_QUIT) return 1;
            TranslateMessage(&message);
            DispatchMessageA(&message);
        }
        if (!IsWindow(window)) return 1;
        int left = 8 + frame * 18;
        RECT dest = {left, 18, left + SPRITE_SIZE, 18 + SPRITE_SIZE};
        DDBLTFX fill = {0};
        fill.dwSize = sizeof(fill);
        fill.dwFillColor = 0x123456 + frame * 0x1000;
        CHECK(IDirectDrawSurface7_Blt(back, NULL, NULL, NULL, DDBLT_WAIT | DDBLT_COLORFILL, &fill));
        CHECK(IDirectDrawSurface7_Blt(back, &dest, sprite, NULL, DDBLT_WAIT | DDBLT_KEYSRC, NULL));
        lock = (DDSURFACEDESC2){0};
        lock.dwSize = sizeof(lock);
        CHECK(IDirectDrawSurface7_Lock(back, NULL, &lock, DDLOCK_WAIT | DDLOCK_READONLY, NULL));
        if (!lock.lpSurface || lock.lPitch < WIDTH * 4) return 1;
        for (int row = 0; row < HEIGHT; ++row) {
            const DWORD *pixels = (const DWORD *)((BYTE *)lock.lpSurface + row * lock.lPitch);
            for (int x = 0; x < WIDTH; ++x) {
                int inside = row >= 18 && row < 18 + SPRITE_SIZE && x >= left && x - left < row - 18;
                DWORD expected = inside ? ink : fill.dwFillColor;
                if ((pixels[x] & 0xffffff) != expected) {
                    fprintf(stderr, "SCENE_MISMATCH frame=%d x=%d y=%d expected=%08lx actual=%08lx\n",
                        frame, x, row, expected, pixels[x]);
                    return 1;
                }
            }
        }
        CHECK(IDirectDrawSurface7_Unlock(back, NULL));
        RECT client;
        POINT origin = {0, 0};
        if (!GetClientRect(window, &client) || !ClientToScreen(window, &origin)) return 1;
        OffsetRect(&client, origin.x, origin.y);
        CHECK(IDirectDrawSurface7_Blt(screen, &client, back, NULL, DDBLT_WAIT, NULL));
    }
    IDirectDrawSurface7_Release(sprite);
    IDirectDrawSurface7_Release(back);
    IDirectDrawSurface7_Release(screen);
    IDirectDrawClipper_Release(clip);
    IDirectDraw7_Release(api);
    DestroyWindow(window);
    printf("PASS present ddraw bits=%u frames=%d pixels=%d\n", (unsigned)(sizeof(void *) * 8),
        FRAMES, WIDTH * HEIGHT * FRAMES);
    return 0;
}
