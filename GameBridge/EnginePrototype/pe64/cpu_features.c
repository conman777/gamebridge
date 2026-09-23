#include "probe.h"

static void cpuid(unsigned leaf, unsigned subleaf, unsigned result[4]) {
    unsigned a, b, c, d;
    __asm__ volatile("cpuid" : "=a"(a), "=b"(b), "=c"(c), "=d"(d)
                     : "a"(leaf), "c"(subleaf));
    result[0] = a; result[1] = b; result[2] = c; result[3] = d;
}

void entry(void) {
    unsigned r[4];
    cpuid(0, 0, r);
    check(r[0] == 1, 10);
    /* The translator identifies its own CPU model; it does not copy M5 flags. */
    check(r[1] == 0x656d6147 && r[3] == 0x64697242 && r[2] == 0x4d566567, 11);
    cpuid(1, 0, r);
    check(r[2] == ((1u << 20) | (1u << 23)), 12);
    /* No AVX, XSAVE, FMA, SSE4.1 or invented extended capabilities. */
    check(r[3] == 0 && (r[1] >> 16 & 255) == 1, 13);
    cpuid(7, 0, r);
    check((r[0] | r[1] | r[2] | r[3]) == 0, 14);
    cpuid(0x80000000, 0, r);
    check(r[0] == 0x80000000 && (r[1] | r[2] | r[3]) == 0, 15);
    cpuid(0x80000001, 0, r);
    check((r[0] | r[1] | r[2] | r[3]) == 0, 16);
    report("GAMEBRIDGE_CPU_FEATURES_OK\n");
    ExitProcess(0);
}
