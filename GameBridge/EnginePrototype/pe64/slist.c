#include "probe.h"

static void fill_bytes(unsigned char *bytes, unsigned length, unsigned char value) {
    unsigned i;
    for (i = 0; i != length; ++i) bytes[i] = value;
}

static void require_zero(const unsigned char *bytes, unsigned length, DWORD code) {
    unsigned i;
    for (i = 0; i != length; ++i) check(bytes[i] == 0, code);
}

static void require_value(const unsigned char *bytes, unsigned length,
                          unsigned char value, DWORD code) {
    unsigned i;
    for (i = 0; i != length; ++i) check(bytes[i] == value, code);
}

void entry(void) {
    /* SLIST_HEADER is 16-byte aligned and exactly 16 bytes on Win64. */
    __declspec(align(16)) unsigned char storage[48];
    PSLIST_HEADER header = (PSLIST_HEADER)(storage + 16);

    fill_bytes(storage, sizeof(storage), 0xa5);
    check((((ULONG_PTR)header) & 0xf) == 0, 60);

    InitializeSListHead(header);
    require_value(storage, 16, 0xa5, 61);
    require_zero(storage + 16, 16, 62);
    require_value(storage + 32, 16, 0xa5, 63);

    /* Reinitialization must clear a previously non-empty-looking header. */
    fill_bytes(storage + 16, 16, 0x5a);
    InitializeSListHead(header);
    require_value(storage, 16, 0xa5, 64);
    require_zero(storage + 16, 16, 65);
    require_value(storage + 32, 16, 0xa5, 66);

    report("GAMEBRIDGE_SLIST_INITIALIZE_OK\n");
    ExitProcess(0);
}
