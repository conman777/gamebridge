#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#include <wchar.h>
#include <windows.h>
#include <stdio.h>

/* The diagnostic wrapper must preserve literal arguments and child exit status. */
int wmain(int argc, wchar_t **argv) {
    if (argc == 4 && !wcscmp(argv[3], L"--wait-for-cleanup-test")) {
        FILE *file = fopen("gamebridge-child-pid.txt", "w");
        if (!file) return 79;
        fprintf(file, "%lu\n", GetCurrentProcessId());
        fclose(file);
        Sleep(INFINITE);
        return 78;
    }
    const wchar_t *expected[] = {
        L"--disable-gpu", L"--single-process", L"two words",
        L"quote\"inside", L"", L"C:\\test path\\", L"unicode-\u00e9\u6f22"
    };
    if (argc != 8) return 80;
    for (int i = 1; i < argc; ++i)
        if (wcscmp(argv[i], expected[i - 1])) return 80 + i;
    return 23;
}
