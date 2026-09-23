#include <errno.h>
#include <pthread.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

#if defined(__APPLE__) && defined(__aarch64__)
#include <libkern/OSCacheControl.h>

extern const unsigned char probe_veneer_mov_start[], probe_veneer_mov_end[];
extern const unsigned char probe_veneer_mov_helper_literal[], probe_veneer_mov_return_branch[];
extern int probe_check_representative_state(void (*fn)(void));

static pthread_key_t teb_key;
static void *public_teb_lookup(void) { return pthread_getspecific(teb_key); }

enum { FORM_MOV_FROM_X18, FORM_LDR_X0_TEB_60 };

static int decode(uint32_t insn, int *form, unsigned *rd)
{
    /* This proof intentionally supports MOV X0,X18, not the general Xd form. */
    if (insn == 0xaa1203e0u) {
        *rd = 0; *form = FORM_MOV_FROM_X18; return 1;
    }
    if (insn == 0xf9403240u) { /* LDR X0,[X18,#0x60] */
        *form = FORM_LDR_X0_TEB_60; *rd = 0; return 1;
    }
    return 0;
}

static int patch_b(uint32_t *at, const void *to)
{
    intptr_t delta = (const char *)to - (const char *)at;
    if ((delta & 3) || delta < -(1LL << 27) || delta >= (1LL << 27)) return 0;
    *at = 0x14000000u | ((uint32_t)(delta >> 2) & 0x03ffffffu);
    return 1;
}

static void *make_probe(uint32_t original)
{
    int form; unsigned rd;
    size_t vsz = (size_t)(probe_veneer_mov_end - probe_veneer_mov_start);
    size_t total = 16 + vsz;
    unsigned char *p = mmap(NULL, total, PROT_READ | PROT_WRITE | PROT_EXEC,
                            MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
    if (p == MAP_FAILED) return NULL;
    pthread_jit_write_protect_np(0);
    /* Entry is the rewritten instruction, followed by RET for its continuation. */
    ((uint32_t *)p)[0] = original;
    ((uint32_t *)p)[1] = 0xd65f03c0u;
    memcpy(p + 16, probe_veneer_mov_start, vsz);
    if (!decode(original, &form, &rd) || !patch_b((uint32_t *)p, p + 16)) goto fail;
    size_t lit = (size_t)(probe_veneer_mov_helper_literal - probe_veneer_mov_start);
    memcpy(p + 16 + lit, &(void *){ public_teb_lookup }, sizeof(void *));
    /* STR X0,[SP,#imm] immediately follows BLR X16: locate its unique encoding. */
    uint32_t *w = (uint32_t *)(p + 16); size_t nw = vsz / 4, store = nw;
    for (size_t i = 0; i < nw; i++) if (w[i] == 0xf90003e0u) { store = i; break; }
    if (store == nw) goto fail;
    if (form == FORM_LDR_X0_TEB_60) {
        /* Replace STR+NOP with load-through-TEB then save the resulting X0. */
        w[store] = 0xf9403000u;
        w[store + 1] = 0xf90003e0u;
    } else {
        w[store] = (w[store] & ~0x003ffc00u) | ((rd & 31u) << 10);
    }
    size_t br = (size_t)(probe_veneer_mov_return_branch - probe_veneer_mov_start);
    if (!patch_b((uint32_t *)(p + 16 + br), p + 4)) goto fail;
    sys_icache_invalidate(p, total);
    pthread_jit_write_protect_np(1);
    return p;
fail:
    pthread_jit_write_protect_np(1);
    munmap(p, total);
    return NULL;
}

struct teb { uint64_t pad[12]; uint64_t peb; };
static void *thread_main(void *arg)
{
    struct teb local = { .peb = (uintptr_t)arg };
    void *mov_code = NULL, *ldr_code = NULL;
    int result = 0;
    if (pthread_setspecific(teb_key, &local)) return (void *)(uintptr_t)1;
    mov_code = make_probe(0xaa1203e0u); /* MOV X0,X18 */
    ldr_code = make_probe(0xf9403240u); /* LDR X0,[X18,#0x60] */
    if (!mov_code || !ldr_code) { result = 2; goto done; }
    for (int i = 0; i < 10000; i++) {
        if (((void *(*)(void))mov_code)() != &local) { result = 3; goto done; }
        if (((uint64_t (*)(void))ldr_code)() != (uintptr_t)arg) { result = 4; goto done; }
        if (!probe_check_representative_state(mov_code)) { result = 5; goto done; }
        if (!probe_check_representative_state(ldr_code)) { result = 6; goto done; }
        sched_yield();
    }
done:
    if (mov_code) munmap(mov_code, 16 + (size_t)(probe_veneer_mov_end - probe_veneer_mov_start));
    if (ldr_code) munmap(ldr_code, 16 + (size_t)(probe_veneer_mov_end - probe_veneer_mov_start));
    return (void *)(uintptr_t)result;
}

int main(void)
{
    pthread_t a, b; void *ra, *rb;
    int have_a = 0, have_b = 0, rc = 0;
    const uint32_t rejected[] = {
        0xaa1203e1u, /* MOV X1,X18 */
        0x2a1203e0u, /* MOV W0,W18 */
        0xaa1e03e0u, /* MOV X0,X30 */
        0xf9402e40u, /* LDR X0,[X18,#0x58] */
        0xf9403260u, /* LDR X0,[X19,#0x60] */
        0xf9403241u, /* LDR X1,[X18,#0x60] */
        0xf8626a40u  /* register-offset x18 form */
    };
    if (pthread_key_create(&teb_key, NULL)) return 1;
    for (size_t i = 0; i < sizeof(rejected) / sizeof(rejected[0]); i++) {
        if (decode(rejected[i], &(int){0}, &(unsigned){0})) {
            fprintf(stderr, "unsupported form %zu accepted\n", i); rc = 2; goto done;
        }
    }
    if (pthread_create(&a, NULL, thread_main, (void *)0xaaaa)) { rc = 3; goto done; }
    have_a = 1;
    if (pthread_create(&b, NULL, thread_main, (void *)0xbbbb)) { rc = 4; goto done; }
    have_b = 1;
    if (pthread_join(a, &ra)) { rc = 5; goto done; }
    have_a = 0;
    if (pthread_join(b, &rb)) { rc = 6; goto done; }
    have_b = 0;
    printf("mov-x18 + ldr-x18 rewrites: %s; unknown-form: rejected\n",
           (!ra && !rb) ? "pass" : "fail");
    rc = (ra || rb) ? 7 : 0;
done:
    if (have_a && pthread_join(a, NULL) && !rc) rc = 8;
    if (have_b && pthread_join(b, NULL) && !rc) rc = 9;
    if (pthread_key_delete(teb_key) && !rc) rc = 10;
    return rc;
}
#else
int main(void) { puts("SKIP: requires arm64 macOS MAP_JIT"); return 77; }
#endif
