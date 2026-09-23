#include "probe.h"

void entry(void) {
    volatile BYTE *p = VirtualAlloc(NULL, 8192, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
    MEMORY_BASIC_INFORMATION first, second;
    DWORD old = 0;
    check(p != NULL, 20);
    check(VirtualQuery((LPCVOID)p, &first, sizeof(first)) == sizeof(first), 21);
    check(first.State == MEM_COMMIT && first.Protect == PAGE_READWRITE &&
          first.AllocationBase == (void *)p && first.RegionSize >= 8192, 22);
    p[0] = 0x31;
    p[4096] = 0x72;
    check(VirtualProtect((void *)p, 4096, PAGE_READONLY, &old) && old == PAGE_READWRITE, 23);
    check(VirtualQuery((LPCVOID)p, &first, sizeof(first)) == sizeof(first), 24);
    check(VirtualQuery((LPCVOID)(p + 4096), &second, sizeof(second)) == sizeof(second), 25);
    check(first.Protect == PAGE_READONLY && first.RegionSize == 4096 &&
          second.Protect == PAGE_READWRITE && second.AllocationBase == (void *)p, 26);
    p[4096] = 0x55;
    check(p[0] == 0x31 && p[4096] == 0x55, 27);
    check(VirtualFree((void *)p, 0, MEM_RELEASE), 28);
    check(VirtualQuery((LPCVOID)p, &first, sizeof(first)) == sizeof(first) && first.State == MEM_FREE, 29);
    report("GAMEBRIDGE_MEMORY_QUERY_ADJACENT_4K_OK\n");
    ExitProcess(0);
}
