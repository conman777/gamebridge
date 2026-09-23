#include "probe.h"
#include <stdint.h>

static volatile BYTE *page;
static volatile LONG filters, caught, invalid_record;
#define SCRATCH_BYTES 1536
__attribute__((noinline)) static void faulting_write(volatile BYTE *p) {
    p[0] = 0x99;
}
__attribute__((noinline)) static void fill_stack(volatile BYTE *buffer) {
    for (unsigned i = 0; i < SCRATCH_BYTES; ++i) buffer[i] = (BYTE)i;
}
__attribute__((noinline)) static LONG observe(EXCEPTION_POINTERS *info, LONG decision) {
    volatile BYTE scratch[SCRATCH_BYTES];
    fill_stack(scratch);
    ++filters;
    if (!info || !info->ExceptionRecord || !info->ContextRecord) {
        invalid_record = 1;
        return decision;
    }
    EXCEPTION_RECORD *record = info->ExceptionRecord;
    CONTEXT *context = info->ContextRecord;
    uintptr_t location = (uintptr_t)record->ExceptionAddress;
    uintptr_t function = (uintptr_t)faulting_write;
    if (record->ExceptionCode != EXCEPTION_ACCESS_VIOLATION ||
        record->NumberParameters != 2 || record->ExceptionInformation[0] != 1 ||
        record->ExceptionInformation[1] != (ULONG_PTR)page ||
        location < function || location >= function + 64 ||
        ((uintptr_t)context & 15) || context->Rip != location ||
        context->Rsp == 0 || !(context->EFlags & 2) ||
        (context->ContextFlags & CONTEXT_CONTROL) != CONTEXT_CONTROL ||
        (context->ContextFlags & CONTEXT_INTEGER) != CONTEXT_INTEGER ||
        scratch[0] != 0 || scratch[SCRATCH_BYTES - 1] != 255)
        invalid_record = 1;
    return decision;
}
void entry(void) {
    DWORD old = 0;
    page = VirtualAlloc(NULL, 8192, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
    check(page != NULL, 90);
    page[0] = 0x31;
    check(VirtualProtect((void *)page, 4096, PAGE_READONLY, &old), 91);
    __try {
        __try {
            faulting_write(page);
        } __except(observe(GetExceptionInformation(), EXCEPTION_CONTINUE_SEARCH)) {
            caught = -1;
        }
    } __except(observe(GetExceptionInformation(), EXCEPTION_EXECUTE_HANDLER)) {
        caught = 1;
    }
    check(filters == 2 && caught == 1 && !invalid_record, 92);
    check(page[0] == 0x31, 93);
    page[4096] = 0x55;
    check(page[4096] == 0x55, 94);
    check(VirtualFree((void *)page, 0, MEM_RELEASE), 95);
    report("GAMEBRIDGE_SEH_RECORD_CONTEXT_SEARCH_OK\n");
    ExitProcess(0);
}
