#include "probe.h"

static volatile LONG handled;
__attribute__((noinline)) static void forbidden_write(volatile BYTE *p) {
    p[0] = 0x99;
}
static int filter(DWORD code) {
    return code == EXCEPTION_ACCESS_VIOLATION ? EXCEPTION_EXECUTE_HANDLER : EXCEPTION_CONTINUE_SEARCH;
}
void entry(void) {
    DWORD old = 0;
    volatile BYTE *p = VirtualAlloc(NULL, 8192, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
    check(p != NULL, 70);
    p[0] = 0x31;
    check(VirtualProtect((void *)p, 4096, PAGE_READONLY, &old), 71);
    __try {
        forbidden_write(p);
    } __except(filter(GetExceptionCode())) {
        handled = 1;
    }
    check(handled == 1 && p[0] == 0x31, 72);
    p[4096] = 0x55;
    check(p[4096] == 0x55, 73);
    check(VirtualFree((void *)p, 0, MEM_RELEASE), 74);
    report("GAMEBRIDGE_4K_FAULT_SEH_RECOVERY_OK\n");
    ExitProcess(0);
}
