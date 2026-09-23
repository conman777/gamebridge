#include "probe.h"

static volatile LONG seen, caught, decision = EXCEPTION_EXECUTE_HANDLER;
__attribute__((noinline)) static void faulting_write(volatile BYTE *p) { p[0] = 0x99; }
__attribute__((noinline)) static LONG inner_filter(void) { ++seen; return decision; }
__attribute__((noinline)) static void attempt(volatile BYTE *p) {
    __try {
        __try { faulting_write(p); }
        __except(inner_filter()) { caught = 1; }
    } __except(EXCEPTION_EXECUTE_HANDLER) { caught = 2; }
}
void entry(void) {
    DWORD old;
    volatile BYTE *p = VirtualAlloc(NULL, 4096, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    check(p != NULL, 100);
    p[0] = 0x31;
    check(VirtualProtect((void *)p, 4096, PAGE_READONLY, &old), 101);
    attempt(p);
    check(seen == 1 && caught == 1 && p[0] == 0x31, 102);
    decision = EXCEPTION_CONTINUE_SEARCH;
    attempt(p);
    check(seen == 2 && caught == 2 && p[0] == 0x31, 103);
    check(VirtualFree((void *)p, 0, MEM_RELEASE), 104);
    report("GAMEBRIDGE_SEH_FILTER_ORDER_OK\n");
    ExitProcess(0);
}
