/* Hosted research only. Separate the Windows API, guest CPUID and actual
 * execution. This fixture is never shipped to a user's Mac. */
#define GB_VECTORS 1
#define main original_vectors
#include "compatibility-probe.c"
#undef main

int main(void) {
    int cpu[4];
    __cpuidex(cpu, 0, 0);
    int top = cpu[0];
    __cpuidex(cpu, 1, 0);
    unsigned flags = cpu[2];
    __cpuidex(cpu, 7, 0);
    unsigned features = cpu[1];
    printf("GUEST max=%d xsave=%d osxsave=%d avx=%d avx2=%d win_xsave=%d win_avx=%d win_avx2=%d\n",
           top, !!(flags & (1u<<26)), !!(flags & (1u<<27)), !!(flags & (1u<<28)),
           !!(features & (1u<<5)), !!IsProcessorFeaturePresent(17), !!IsProcessorFeaturePresent(39),
           !!IsProcessorFeaturePresent(40));
    fflush(stdout);
    if (flags & (1u<<27)) printf("YMM enabled=%d\n", ymm_enabled());
    typedef DWORD64 (WINAPI *enabled_fn)(void);
    enabled_fn enabled = (enabled_fn)GetProcAddress(GetModuleHandleA("kernel32.dll"), "GetEnabledXStateFeatures");
    if (enabled) printf("XSTATE mask=%llx\n", (unsigned long long)enabled());
    int result = original_vectors();
    if (result != 0 || !IsProcessorFeaturePresent(40)) return result;
    /* Wine claims AVX2. Check in this disposable process even when the
     * guest CPUID guard skipped it. Keep a crash out of the host app. */
    fflush(stdout);
    int input[8], out[8], base = GetTickCount() & 0xffff;
    for (int i=0; i<8; ++i) input[i] = base + 13 * i;
    exchange_halves(input, out);
    for (int i=0; i<8; ++i) REQUIRE(out[i] == base + 13 * (i^4) + 7);
    puts("COMPUTED AVX2 after Windows advertised the feature");
    return 0;
}
