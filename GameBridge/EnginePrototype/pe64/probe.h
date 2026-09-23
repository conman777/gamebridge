#include <windows.h>

static void check(int condition, DWORD code) {
    if (!condition) ExitProcess(code);
}
static void report(const char *text) {
    DWORD length = 0, written = 0;
    while (text[length]) ++length;
    check(WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), text, length, &written, NULL)
          && written == length, 250);
}
