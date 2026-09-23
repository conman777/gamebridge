#include "probe.h"
typedef UINT (WINAPI *DirA)(LPSTR, UINT);
typedef UINT (WINAPI *DirW)(LPWSTR, UINT);
static void test_a(DirA get_dir) {
    char buffer[260];
    UINT required = get_dir(NULL, 0);
    check(required > 3 && required < 259, 181);
    for (unsigned i = 0; i < 260; ++i) buffer[i] = 0x55;
    check(get_dir(buffer, required - 1) == required, 182);
    check(buffer[required - 1] == 0x55 && buffer[required] == 0x55, 183);
    check(get_dir(buffer, required) == required - 1, 184);
    check(buffer[0] == 'C' && buffer[1] == ':' && buffer[2] == '\\', 185);
    check(buffer[required - 1] == 0 && buffer[required] == 0x55, 186);
}
static void test_w(DirW get_dir) {
    WCHAR buffer[260];
    UINT required = get_dir(NULL, 0);
    check(required > 3 && required < 259, 191);
    for (unsigned i = 0; i < 260; ++i) buffer[i] = 0x5555;
    check(get_dir(buffer, required - 1) == required, 192);
    check(buffer[required - 1] == 0x5555 && buffer[required] == 0x5555, 193);
    check(get_dir(buffer, required) == required - 1, 194);
    check(buffer[0] == L'C' && buffer[1] == L':' && buffer[2] == L'\\', 195);
    check(buffer[required - 1] == 0 && buffer[required] == 0x5555, 196);
}
void entry(void) {
    test_a(GetWindowsDirectoryA); test_w(GetWindowsDirectoryW);
    test_a(GetSystemDirectoryA); test_w(GetSystemDirectoryW);
    report("GAMEBRIDGE_DIRECTORY_BUFFER_ABI_OK\n");
    ExitProcess(0);
}
