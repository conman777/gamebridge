/* Measure our own normal ARM64 process's address space. No other process,
 * special entitlement, executable guest memory, or system setting is touched. */
#include <errno.h>
#include <inttypes.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdio.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <unistd.h>

int main(void)
{
    const mach_vm_address_t target = 0x7ffe0000;
    const size_t length = (size_t)sysconf(_SC_PAGESIZE);
    int translated = 0;
    size_t translated_size = sizeof(translated);
    int query = sysctlbyname("sysctl.proc_translated", &translated, &translated_size, NULL, 0);
    printf("host_page_size=%zu translated_query=%d translated=%d\n", length, query, translated);
    if (translated) return 2;

    mach_vm_address_t region = target;
    mach_vm_size_t size = 0;
    vm_region_basic_info_data_64_t info = {0};
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t status = mach_vm_region(mach_task_self(), &region, &size,
        VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count, &object);
    printf("region_status=%d next_region=0x%llx size=0x%llx protection=%d max=%d\n",
           status, region, size, info.protection, info.max_protection);
    if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
    if (status == KERN_SUCCESS && region <= target && target < region + size) {
        puts("Target is occupied; refusing MAP_FIXED overwrite.");
        return 3;
    }
    void *control = mmap(NULL, length, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    int control_error = errno;
    printf("normal_mapping_ok=%d errno_if_failed=%d\n", control != MAP_FAILED,
           control == MAP_FAILED ? control_error : 0);
    if (control != MAP_FAILED) munmap(control, length);

    /* Single-threaded fixture, verified unoccupied address, exact one host page. */
    errno = 0;
    void *low = mmap((void *)(uintptr_t)target, length, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0);
    int low_error = errno;
    printf("low_mapping_ok=%d errno_if_failed=%d\n", low != MAP_FAILED,
           low == MAP_FAILED ? low_error : 0);
    if (low != MAP_FAILED) munmap(low, length);
    mach_vm_address_t requested = target;
    status = mach_vm_allocate(mach_task_self(), &requested, length, VM_FLAGS_FIXED);
    printf("mach_low_allocate_status=%d address=0x%llx\n", status, requested);
    if (status == KERN_SUCCESS) mach_vm_deallocate(mach_task_self(), requested, length);
    return 0;
}
