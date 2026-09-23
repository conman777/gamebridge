/* Read-only geometry for visible CS2 windows in the current Wine prefix. */
#include <windows.h>
#include <stdio.h>
#include <wchar.h>

static unsigned found;
static BOOL CALLBACK inspect_window(HWND window, LPARAM unused) {
    DWORD pid = 0, count = 32768;
    WCHAR path[32768];
    RECT wr, cr;
    POINT corners[2];
    MONITORINFO mi = {0};
    DEVMODEW mode = {0};
    HANDLE process;
    (void)unused;
    if (!IsWindowVisible(window)) return TRUE;
    GetWindowThreadProcessId(window, &pid);
    process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!process) return TRUE;
    BOOL valid = QueryFullProcessImageNameW(process, 0, path, &count);
    CloseHandle(process);
    if (!valid) return TRUE;
    WCHAR *name = wcsrchr(path, L'\\');
    if (!name || _wcsicmp(name + 1, L"cs2.exe")) return TRUE;
    if (!GetWindowRect(window, &wr) || !GetClientRect(window, &cr)) return TRUE;
    corners[0] = (POINT){cr.left, cr.top};
    corners[1] = (POINT){cr.right, cr.bottom};
    if (!ClientToScreen(window, corners) || !ClientToScreen(window, corners + 1)) return TRUE;
    mi.cbSize = sizeof(mi);
    if (!GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &mi)) return TRUE;
    RECT screen_client = {corners[0].x, corners[0].y, corners[1].x, corners[1].y};
    printf("cs2_window=%u windows_pid=%lu minimized=%d foreground=%d\n", ++found,
        pid, IsIconic(window), GetForegroundWindow() == window);
    printf("window_rect=%ld,%ld,%ld,%ld client_size=%ldx%ld\n",
        wr.left, wr.top, wr.right, wr.bottom, cr.right-cr.left, cr.bottom-cr.top);
    printf("client_screen_rect=%ld,%ld,%ld,%ld monitor_rect=%ld,%ld,%ld,%ld\n",
        screen_client.left, screen_client.top, screen_client.right, screen_client.bottom,
        mi.rcMonitor.left, mi.rcMonitor.top, mi.rcMonitor.right, mi.rcMonitor.bottom);
    printf("client_covers_monitor=%d style=0x%08lx exstyle=0x%08lx\n",
        EqualRect(&screen_client, &mi.rcMonitor), (unsigned long)GetWindowLongW(window, GWL_STYLE),
        (unsigned long)GetWindowLongW(window, GWL_EXSTYLE));
    mode.dmSize = sizeof(mode);
    if (EnumDisplaySettingsW(NULL, ENUM_CURRENT_SETTINGS, &mode))
        printf("desktop_mode=%lux%lu refresh_hz=%lu\n", mode.dmPelsWidth, mode.dmPelsHeight, mode.dmDisplayFrequency);
    return TRUE;
}

int main(void) {
    EnumWindows(inspect_window, 0);
    printf("cs2_visible_windows=%u\n", found);
    return found ? 0 : 1;
}
