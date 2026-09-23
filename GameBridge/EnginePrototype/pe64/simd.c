#include "probe.h"
#include <emmintrin.h>

static volatile __m128d left = {1.5, 2.25};
static volatile __m128d right = {4.0, 8.0};
static volatile unsigned char movemask_bytes[16] = {
    0x80, 0x00, 0xff, 0x7f, 0x80, 0x01, 0x80, 0x00,
    0x00, 0x80, 0x00, 0x80, 0x7f, 0x80, 0x00, 0xff,
};
static volatile unsigned bit_scan_input = 0x00200000;
static volatile unsigned bit_scan_reverse_input = 0x00200000;
__attribute__((noinline)) static int run_movemask_probe(void) {
    __m128i mask_input = *(const volatile __m128i *)movemask_bytes;
    return _mm_movemask_epi8(mask_input);
}
__attribute__((noinline)) static unsigned run_bsf_probe(void) {
    unsigned result;
    __asm__ volatile("bsfl %1, %0" : "=r"(result) : "r"(bit_scan_input) : "cc");
    return result;
}
__attribute__((noinline)) static unsigned run_bsr_probe(void) {
    unsigned result;
    __asm__ volatile("bsrl %1, %0" : "=r"(result) : "r"(bit_scan_reverse_input) : "cc");
    return result;
}
void entry(void) {
    double out[2];
    __m128d a = left;
    __m128d b = right;
    _mm_storeu_pd(out, _mm_add_pd(_mm_mul_pd(a, b), a));
    check(out[0] == 7.5 && out[1] == 20.25, 30);
    check(run_movemask_probe() == 0xaa55, 31);
    check(run_bsf_probe() == 21, 32);
    check(run_bsr_probe() == 21, 33);
    report("GAMEBRIDGE_SSE2_ARITHMETIC_OK\n");
    ExitProcess(0);
}
