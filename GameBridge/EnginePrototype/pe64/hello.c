#include <windows.h>

void entry(void) {
    const char message[] = "GAMEBRIDGE_PE64_API_OK\n";
    DWORD written = 0;
    BOOL ok = WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), message,
                        sizeof(message) - 1, &written, NULL);
    ExitProcess(ok && written == sizeof(message) - 1 ? 0 : 11);
}
