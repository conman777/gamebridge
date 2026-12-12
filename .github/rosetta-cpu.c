/* Hosted research only. Separate the Windows API, guest CPUID and actual
 * execution. This fixture is never shipped to a user's Mac. */
#define GB_VECTORS 1
#define main original_vectors
#include "compatibility-probe.c"
#undef main

int main(int argc, char **argv) {
    int cpu[4];
    __cpuidex(cpu, 0, 0);
    int top = cpu[0];
    __cpuidex(cpu, 1, 0);
    unsigned flags = cpu[2];
    __cpuidex(cpu, 7, 0);
    unsigned features = cpu[1];
    printf("GUEST max=%d xsave=%d osxsave=%d avx=%d avx2=%d win_xsave=%d win_avx=%d win_avx2=%d\n",
           top, !!(flags & (1u<<26)), !!(flags & (1u<<27)), !!(flags & (1u<<28)),
           !!(features & (1u<<5)), !!IsProcessorFeaturePresent(PF_XSAVE_ENABLED),
           !!IsProcessorFeaturePresent(PF_AVX_INSTRUCTIONS_AVAILABLE), !!IsProcessorFeaturePresent(PF_AVX2_INSTRUCTIONS_AVAILABLE));
    fflush(stdout);
    if ((flags & (1u<<26)) && (flags & (1u<<27))) printf("YMM enabled=%d\n", ymm_enabled());
    typedef DWORD64 (WINAPI *enabled_fn)(void);
    enabled_fn enabled = (enabled_fn)GetProcAddress(GetModuleHandleA("kernel32.dll"), "GetEnabledXStateFeatures");
    if (enabled) printf("XSTATE mask=%llx\n", (unsigned long long)enabled());
    fflush(stdout);
    return original_vectors(argc, argv);
}
