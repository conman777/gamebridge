/* Owned-window GDI readback check. Pixel success is not a Mac screen inspection. */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>

#define SAMPLE_COLOR RGB(24, 120, 200)

static LRESULT CALLBACK window_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
    if (message == WM_PAINT) {
        PAINTSTRUCT paint;
        RECT client;
        HDC dc = BeginPaint(window, &paint);
        HBRUSH brush = CreateSolidBrush(SAMPLE_COLOR);
        GetClientRect(window, &client);
        FillRect(dc, &client, brush);
        DeleteObject(brush);
        EndPaint(window, &paint);
        return 0;
    }
    if (message == WM_CLOSE) {
        DestroyWindow(window);
        return 0;
    }
    if (message == WM_DESTROY) {
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(window, message, wparam, lparam);
}

int wmain(void)
{
    WNDCLASSW cls = {0};
    HWND window;
    HDC dc;
    MSG message;
    COLORREF pixel;
    ULONGLONG deadline;
    setvbuf(stdout, NULL, _IONBF, 0);
    cls.hInstance = GetModuleHandleW(NULL);
    cls.lpfnWndProc = window_proc;
    cls.lpszClassName = L"GameBridgeGDIProbe";
    if (!RegisterClassW(&cls)) return 2;
    window = CreateWindowW(cls.lpszClassName, L"GameBridge native window painting test",
                           WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT, 400, 260,
                           NULL, NULL, cls.hInstance, NULL);
    if (!window) return 3;
    ShowWindow(window, SW_SHOW);
    UpdateWindow(window);
    GdiFlush();
    dc = GetDC(window);
    if (!dc) { DestroyWindow(window); return 4; }
    pixel = GetPixel(dc, 32, 32);
    ReleaseDC(window, dc);
    printf("GAMEBRIDGE_GDI_PIXEL expected=%08lx actual=%08lx pass=%d\n",
           (unsigned long)SAMPLE_COLOR, (unsigned long)pixel, pixel == SAMPLE_COLOR);
    deadline = GetTickCount64() + 10000;
    while (GetTickCount64() < deadline && IsWindow(window)) {
        while (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
            if (message.message == WM_QUIT) break;
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
        Sleep(10);
    }
    if (IsWindow(window)) DestroyWindow(window);
    return pixel == SAMPLE_COLOR ? 0 : 1;
}
