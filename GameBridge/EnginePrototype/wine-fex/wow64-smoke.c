#include <windows.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv)
{
    if (argc > 1 && !strcmp(argv[1], "child")) return 42;
    USHORT guest, host;
    if (!IsWow64Process2(GetCurrentProcess(), &guest, &host) ||
        guest != IMAGE_FILE_MACHINE_I386 || host != IMAGE_FILE_MACHINE_ARM64) return 1;
    const char data[] = "GameBridge WoW64";
    char readback[sizeof(data)];
    DWORD count;
    HANDLE file = CreateFileA("wow64-smoke.tmp", GENERIC_READ | GENERIC_WRITE, 0, NULL,
                              CREATE_NEW, FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE, NULL);
    if (file == INVALID_HANDLE_VALUE) return 2;
    BOOL success = WriteFile(file, data, sizeof(data), &count, NULL) && count == sizeof(data) &&
                   SetFilePointer(file, 0, NULL, FILE_BEGIN) == 0 &&
                   ReadFile(file, readback, sizeof(readback), &count, NULL) &&
                   count == sizeof(readback) && !memcmp(data, readback, sizeof(data));
    CloseHandle(file);
    if (!success) return 3;
    HWND window = CreateWindowExA(0, "STATIC", "GameBridge WoW64 smoke", WS_OVERLAPPEDWINDOW,
                                  CW_USEDEFAULT, CW_USEDEFAULT, 360, 180, NULL, NULL,
                                  GetModuleHandleA(NULL), NULL);
    if (!window) return 4;
    ShowWindow(window, SW_SHOW);
    UpdateWindow(window);
    char exe[MAX_PATH];
    if (!GetModuleFileNameA(NULL, exe, sizeof(exe))) return 5;
    char args[MAX_PATH + 16];
    snprintf(args, sizeof(args), "\"%s\" child", exe);
    STARTUPINFOA startup = {.cb = sizeof(startup)};
    PROCESS_INFORMATION child;
    if (!CreateProcessA(exe, args, NULL, NULL, FALSE, 0, NULL, NULL, &startup, &child)) return 6;
    DWORD result;
    success = WaitForSingleObject(child.hProcess, 10000) == WAIT_OBJECT_0 &&
              GetExitCodeProcess(child.hProcess, &result) && result == 42;
    CloseHandle(child.hThread);
    CloseHandle(child.hProcess);
    DestroyWindow(window);
    if (!success) return 7;
    printf("PASS guest=0x%04x host=0x%04x file=verified window=created child_exit=42\n", guest, host);
    return 0;
}
