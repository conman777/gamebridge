#include "probe.h"
#include <nmmintrin.h>

/*
 * This fixture deliberately exercises the instruction forms implemented by
 * wie-cpu.  The target attributes keep the cross-compiler's baseline target
 * while allowing these functions to contain SSE4.2/POPCNT instructions.
 */
static volatile unsigned long long crc_input = 0x0123456789abcdefULL;
static volatile unsigned long long pop_input = 0xf0f0f0000000000fULL;
static volatile __m128i cmp_a = {7, 2};
static volatile __m128i cmp_b = {9, 1};
static volatile __m128i string_a = {'a' | ((long long)'e' << 8) |
                                    ((long long)'i' << 16) | ((long long)'o' << 24) |
                                    ((long long)'u' << 32), 0};
static volatile __m128i string_b = {'x' | ((long long)'y' << 8) |
                                    ((long long)'o' << 16) | ((long long)'z' << 24), 0};

__attribute__((target("sse4.2,crc32"), noinline)) static unsigned long long run_crc64(void) {
    return _mm_crc32_u64(0, crc_input);
}

__attribute__((target("popcnt"), noinline)) static unsigned run_popcnt(void) {
    return (unsigned)__builtin_popcountll(pop_input);
}

__attribute__((target("sse4.2"), noinline)) static int run_pcmpgtq(void) {
    const __m128i a = cmp_a;
    const __m128i b = cmp_b;
    const __m128i r = _mm_cmpgt_epi64(a, b);
    return _mm_movemask_epi8(r);
}

__attribute__((target("sse4.2"), noinline)) static int run_cmpestri(void) {
    const __m128i needle = string_a;
    const __m128i haystack = string_b;
    return _mm_cmpestri(needle, 5, haystack, 4,
                        _SIDD_UBYTE_OPS | _SIDD_CMP_EQUAL_ANY |
                        _SIDD_POSITIVE_POLARITY | _SIDD_LEAST_SIGNIFICANT);
}

__attribute__((target("sse4.2"), noinline)) static int run_cmpistrm(void) {
    const __m128i needle = string_a;
    const __m128i haystack = string_b;
    const __m128i mask = _mm_cmpistrm(needle, haystack,
                                      _SIDD_UBYTE_OPS | _SIDD_CMP_EQUAL_ANY |
                                      _SIDD_POSITIVE_POLARITY |
                                      _SIDD_BIT_MASK);
    return _mm_cvtsi128_si32(mask);
}

void entry(void) {
    check(run_pcmpgtq() == 0xff00, 40);
    check(run_cmpestri() == 2, 41);
    check(run_cmpistrm() == (1 << 2), 42);
    check(run_crc64() == 0xe9986aa9ULL, 43);
    check(run_popcnt() == 16, 44);
    report("GAMEBRIDGE_SSE42_OK\n");
    ExitProcess(0);
}
