#include "probe.h"

void entry(void) {
    DWORD written = 0;
    SetLastError(0);
    BOOL result = WriteFile(INVALID_HANDLE_VALUE, "x", 1, &written, NULL);
    check(!result && GetLastError() == ERROR_INVALID_HANDLE, 60);
    report("GAMEBRIDGE_INVALID_HANDLE_REJECTED_OK\n");
    ExitProcess(0);
}
