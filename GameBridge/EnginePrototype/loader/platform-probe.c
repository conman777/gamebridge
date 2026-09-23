#include <errno.h>
#include <mach/mach.h>
#include <mach/mach_traps.h>
#include <os/arch/arm64.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <unistd.h>

#if !defined(__arm64__)
#error Native arm64 required
#endif

/* This is an isolated platform fixture, not a Wine or PE executable loader. */
int platform_probe(int exercise) {
    setbuf(stdout, NULL);
    int translated = -1;
    size_t length = sizeof(translated);
    int query = sysctlbyname("sysctl.proc_translated", &translated, &length, NULL, 0);
    long page = sysconf(_SC_PAGESIZE);
    printf("{\"stage\":\"identity\",\"arch\":\"arm64\",\"page_size\":%ld,"
           "\"translated\":%d,\"query_errno\":%d}\n", page, translated, query ? errno : 0);
    if (!exercise) return 0;
    if (query || translated != 0 || page != 4096) {
        puts("{\"stage\":\"required_environment\",\"pass\":false}");
        return 1;
    }
    /* MAP_FIXED replaces only our own fixture's PAGEZERO reservation. */
    void *target = (void *)0x7ffe0000ULL;
    void *mapped = mmap(target, 4096, PROT_READ | PROT_WRITE,
                        MAP_ANON | MAP_PRIVATE | MAP_FIXED, -1, 0);
    int mapping_errno = mapped == MAP_FAILED ? errno : 0;
    int good = mapped == target;
    if (good) {
        volatile unsigned *word = mapped;
        *word = 0x47524247;
        good = *word == 0x47524247;
        if (munmap(mapped, 4096)) good = 0;
    }
    printf("{\"stage\":\"low_address_mapping\",\"pass\":%s,\"errno\":%d}\n",
           good ? "true" : "false", mapping_errno);
    if (!good) return 2;
    kern_return_t tso = thread_set_x86_64_compat(1);
    kern_return_t restored = tso == KERN_SUCCESS ? thread_set_x86_64_compat(0) : tso;
    printf("{\"stage\":\"thread_tso\",\"enable_result\":%d,\"restore_result\":%d}\n", tso, restored);
    if (tso != KERN_SUCCESS || restored != KERN_SUCCESS) return 3;
    /* Enter and leave without accessing Cocoa or libc in custom ABI mode. */
    os_set_custom_x18_abi_enabled(true);
    int entered = os_custom_x18_abi_enabled();
    os_set_custom_x18_abi_enabled(false);
    int exited = !os_custom_x18_abi_enabled();
    printf("{\"stage\":\"x18_mode_switch\",\"pass\":%s}\n", entered && exited ? "true" : "false");
    return entered && exited ? 0 : 4;
}
