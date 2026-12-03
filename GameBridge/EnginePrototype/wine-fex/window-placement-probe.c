/* Account-free Wine placement check. Build with x86_64-w64-mingw32-clang -luser32. */
#include <windows.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>

static BOOL check_placement(const char *name, DWORD style, int x, int y, int width, int height,
                            const RECT *work, BOOL stays_offscreen, BOOL move)
{
    const WCHAR *class_name = L"GameBridgePlacementProbe";
    HWND window = CreateWindowExW(0, class_name, L"GameBridge placement fixture",
                                  style, move ? work->left : x, move ? work->top : y,
                                  width, height, NULL, NULL, GetModuleHandleW(NULL), NULL);
    RECT frame = {0}, client = {0};
    BOOL passed = FALSE;
    ULONGLONG deadline = GetTickCount64() + 500;

    if (!window) return FALSE;
    if (move && !SetWindowPos(window, NULL, x, y, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE))
    {
        DestroyWindow(window);
        return FALSE;
    }
    do
    {
        MSG message;
        while (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE))
            DispatchMessageW(&message);
        Sleep(10);
    } while (GetTickCount64() < deadline);

    if (GetWindowRect(window, &frame) && GetClientRect(window, &client))
    {
        if (stays_offscreen)
        {
            RECT intersection;
            passed = !IntersectRect(&intersection, &frame, work) &&
                     client.right == width && client.bottom == height;
        }
        else
        {
            LONG work_width = work->right - work->left;
            LONG work_height = work->bottom - work->top;
            /* Wine's cached monitor work area can differ from AppKit's live
             * visible frame by a few pixels as the Dock changes. The Cocoa
             * probe checks exact containment against the live visible frame. */
            const LONG work_area_slop = 4;
            passed = frame.left >= work->left - work_area_slop && frame.top >= work->top - work_area_slop &&
                     frame.right <= work->right + work_area_slop && frame.bottom <= work->bottom + work_area_slop &&
                     labs(client.right - min(width, work_width)) <= work_area_slop &&
                     labs(client.bottom - min(height, work_height)) <= work_area_slop;
        }
    }

    printf("%s %s frame=(%ld,%ld)-(%ld,%ld) client=%ldx%ld\n", name, passed ? "PASS" : "FAIL",
           frame.left, frame.top, frame.right, frame.bottom, client.right, client.bottom);
    DestroyWindow(window);
    return passed;
}

int main(void)
{
    WNDCLASSW window_class = {0};
    POINT origin = {0};
    MONITORINFO monitor = {.cbSize = sizeof(monitor)};
    int offscreen = GetSystemMetrics(SM_XVIRTUALSCREEN) + GetSystemMetrics(SM_CXVIRTUALSCREEN) + 200;
    DWORD visible = WS_POPUP | WS_VISIBLE;
    BOOL passed;

    window_class.hInstance = GetModuleHandleW(NULL);
    window_class.lpszClassName = L"GameBridgePlacementProbe";
    window_class.lpfnWndProc = DefWindowProcW;
    if (!RegisterClassW(&window_class) ||
        !GetMonitorInfoW(MonitorFromPoint(origin, MONITOR_DEFAULTTOPRIMARY), &monitor))
        return 2;

    passed = check_placement("stranded", visible, offscreen, 760, 300, 650, &monitor.rcWork, FALSE, FALSE);
    passed &= check_placement("visible move", visible, offscreen, 760, 300, 650, &monitor.rcWork, FALSE, TRUE);
    passed &= check_placement("oversized", visible, offscreen, 760,
                              monitor.rcWork.right - monitor.rcWork.left + 200,
                              monitor.rcWork.bottom - monitor.rcWork.top + 120, &monitor.rcWork, FALSE, FALSE);
    passed &= check_placement("hidden", WS_POPUP, offscreen, 760, 300, 650, &monitor.rcWork, TRUE, FALSE);
    passed &= check_placement("positive sentinel", visible, 100000, 100000, 300, 650, &monitor.rcWork, TRUE, FALSE);
    passed &= check_placement("negative sentinel", visible, INT_MIN, -100000, 300, 650, &monitor.rcWork, TRUE, TRUE);
    passed &= check_placement("tiny helper", visible, offscreen, 760, 2, 2, &monitor.rcWork, TRUE, FALSE);
    return passed ? 0 : 1;
}
