#include "probe.h"

static HWND status;
static int clicked, typed, destroyed;

static LRESULT CALLBACK window_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
    case WM_COMMAND:
        if (LOWORD(wp) == 101 && HIWORD(wp) == BN_CLICKED) {
            clicked = 1;
            check(SetWindowTextA(status, "Mouse input received. Now press G."), 83);
            SetFocus(hwnd);
            check(GetFocus() == hwnd, 86);
            report("GAMEBRIDGE_GUI_MOUSE_OK\n");
        }
        if (LOWORD(wp) == 102 && HIWORD(wp) == BN_CLICKED) DestroyWindow(hwnd);
        return 0;
    case WM_CHAR:
        if (wp == 'g' || wp == 'G') {
            typed = 1;
            check(SetWindowTextA(status, "Keyboard input received. Close to finish."), 84);
            report("GAMEBRIDGE_GUI_KEYBOARD_OK\n");
        }
        return 0;
    case WM_TIMER:
        InvalidateRect(hwnd, NULL, FALSE);
        return 0;
    case WM_PAINT: {
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(hwnd, &ps);
        FillRect(dc, &ps.rcPaint, (HBRUSH)(COLOR_WINDOW + 1));
        EndPaint(hwnd, &ps);
        return 0;
    }
    case WM_DESTROY:
        KillTimer(hwnd, 1);
        destroyed = 1;
        report("GAMEBRIDGE_GUI_DESTROY_OK\n");
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcA(hwnd, msg, wp, lp);
}
void entry(void) {
    HINSTANCE instance = GetModuleHandleA(NULL);
    WNDCLASSEXA wc = {0};
    MSG msg;
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = window_proc;
    wc.hInstance = instance;
    wc.hbrBackground = (HBRUSH)(COLOR_WINDOW + 1);
    wc.lpszClassName = "GameBridgePE64Probe";
    check(RegisterClassExA(&wc) != 0, 80);
    HWND hwnd = CreateWindowExA(0, wc.lpszClassName, "GameBridge PE64 Test",
        WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, 80, 80, 640, 320, NULL, NULL, instance, NULL);
    check(hwnd != NULL, 81);
    status = CreateWindowExA(0, "STATIC", "Windows x64 test on an ARM64 macOS engine.",
        WS_CHILD | WS_VISIBLE, 24, 24, 580, 40, hwnd, NULL, instance, NULL);
    HWND mouse = CreateWindowExA(0, "BUTTON", "Test mouse input", WS_CHILD | WS_VISIBLE,
        24, 100, 220, 42, hwnd, (HMENU)101, instance, NULL);
    HWND close = CreateWindowExA(0, "BUTTON", "Close test", WS_CHILD | WS_VISIBLE,
        24, 170, 220, 42, hwnd, (HMENU)102, instance, NULL);
    check(status && mouse && close, 82);
    check(SetTimer(hwnd, 1, 100, NULL) != 0, 88);
    ShowWindow(hwnd, SW_SHOW);
    InvalidateRect(hwnd, NULL, TRUE);
    report("GAMEBRIDGE_GUI_CREATED_OK\n");
    BOOL result;
    while ((result = GetMessageA(&msg, NULL, 0, 0)) > 0) {
        TranslateMessage(&msg);
        DispatchMessageA(&msg);
    }
    check(result == 0 && msg.message == WM_QUIT && msg.wParam == 0 && destroyed, 87);
    check(clicked && typed, 85);
    report("GAMEBRIDGE_GUI_INTERACTIVE_OK\n");
    ExitProcess(0);
}
