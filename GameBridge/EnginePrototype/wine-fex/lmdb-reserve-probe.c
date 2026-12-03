/* Build with x86_64-w64-mingw32-clang, linking mdb.c and midl.c from LMDB.
 * LMDB 74dd6c3ec648c31857fe0a100f11c2a34619e2d7 exercises incremental
 * Windows mappings. LMDB 0.9.33 exercises the older pre-sized mappings. */
#include <windows.h>
#include <winternl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "lmdb.h"

typedef NTSTATUS (NTAPI *nt_create_section)(HANDLE *, ACCESS_MASK, OBJECT_ATTRIBUTES *,
        LARGE_INTEGER *, ULONG, ULONG, HANDLE);
typedef NTSTATUS (NTAPI *nt_map_view)(HANDLE, HANDLE, void **, ULONG_PTR, SIZE_T,
        LARGE_INTEGER *, SIZE_T *, ULONG, ULONG, ULONG);

#define CHECK(expression) do { \
    if (!(expression)) { \
        fprintf(stderr, "line %d: %s failed (Win32 error %lu)\n", __LINE__, #expression, GetLastError()); \
        exit(1); \
    } \
} while (0)

#define MDB_CHECK(expression) do { \
    int rc = (expression); \
    if (rc) { \
        fprintf(stderr, "line %d: %s failed (%d: %s)\n", __LINE__, #expression, rc, mdb_strerror(rc)); \
        exit(1); \
    } \
} while (0)

static void seek_to(HANDLE file, ULONGLONG offset)
{
    LARGE_INTEGER position;
    position.QuadPart = offset;
    CHECK(SetFilePointerEx(file, position, NULL, FILE_BEGIN));
}

static void resize_file(HANDLE file, ULONGLONG size)
{
    seek_to(file, size);
    CHECK(SetEndOfFile(file));
}

static ULONGLONG file_size(HANDLE file)
{
    LARGE_INTEGER size;
    CHECK(GetFileSizeEx(file, &size));
    return size.QuadPart;
}

static void temp_name(char path[MAX_PATH])
{
    char directory[MAX_PATH];
    DWORD len = GetTempPathA(MAX_PATH, directory);
    CHECK(len && len < MAX_PATH);
    CHECK(GetTempFileNameA(directory, "gbl", 0, path));
}

static HANDLE open_file(const char *path, DWORD disposition)
{
    HANDLE file = CreateFileA(path, GENERIC_READ | GENERIC_WRITE,
            FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, disposition, FILE_ATTRIBUTE_NORMAL, NULL);
    CHECK(file != INVALID_HANDLE_VALUE);
    return file;
}

static void verify_byte(HANDLE file, ULONGLONG offset, unsigned char expected)
{
    unsigned char value;
    DWORD count;
    seek_to(file, offset);
    CHECK(ReadFile(file, &value, 1, &count, NULL) && count == 1);
    CHECK(value == expected);
}

static void win32_view(SIZE_T capacity, DWORD attributes, SIZE_T initial_size)
{
    char path[MAX_PATH];
    HANDLE file, section;
    volatile unsigned char *view;

    temp_name(path);
    file = open_file(path, CREATE_ALWAYS);
    resize_file(file, initial_size);
    section = CreateFileMappingW(file, NULL, PAGE_READWRITE | attributes,
            (DWORD)((ULONGLONG)capacity >> 32), (DWORD)capacity, NULL);
    CHECK(section);
    CHECK(file_size(file) == capacity);
    view = MapViewOfFileEx(section, FILE_MAP_WRITE, 0, 0, capacity, NULL);
    CHECK(view);
    view[capacity - 1] = 0x65;
    CHECK(FlushViewOfFile((const void *)(view + capacity - 4096), 4096));
    CHECK(UnmapViewOfFile((const void *)view));
    CHECK(CloseHandle(section));
    CHECK(CloseHandle(file));
    file = open_file(path, OPEN_EXISTING);
    verify_byte(file, capacity - 1, 0x65);
    CHECK(CloseHandle(file));
    CHECK(DeleteFileA(path));
    printf("PASS Win32 file mapping: %llu MiB, initial EOF %llu, SEC_RESERVE %s\n",
            (unsigned long long)(capacity >> 20), (unsigned long long)initial_size, attributes ? "on" : "off");
}

static void expect_state(const void *address, DWORD state)
{
    MEMORY_BASIC_INFORMATION info;
    CHECK(VirtualQuery(address, &info, sizeof(info)) == sizeof(info));
    CHECK(info.State == state && info.Type == MEM_MAPPED);
}

static void reserved_view(SIZE_T capacity, ULONG attributes, BOOL write_view)
{
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    nt_create_section create = (nt_create_section)GetProcAddress(ntdll, "NtCreateSection");
    nt_map_view map = (nt_map_view)GetProcAddress(ntdll, "NtMapViewOfSection");
    char path[MAX_PATH];
    HANDLE file, section;
    void *address = NULL;
    volatile unsigned char *view;
    unsigned char value = 0x62;
    DWORD count, protection = write_view ? PAGE_READWRITE : PAGE_READONLY;
    NTSTATUS status;
    SIZE_T size = capacity;

    CHECK(create && map);
    temp_name(path);
    file = open_file(path, CREATE_ALWAYS);
    resize_file(file, 8192);
    CHECK(!create(&section, SECTION_MAP_READ, NULL, NULL, PAGE_READONLY, attributes, file));
    status = map(section, GetCurrentProcess(), &address, 0, 0, NULL, &size, 2, MEM_RESERVE, PAGE_READONLY);
    CHECK((unsigned long)status == 0xc0000022);
    CHECK(CloseHandle(section));

    status = create(&section, SECTION_MAP_READ | (write_view ? SECTION_MAP_WRITE : 0),
            NULL, NULL, PAGE_READWRITE, attributes, file);
    if (status) fprintf(stderr, "NtCreateSection status %#lx\n", (unsigned long)status);
    CHECK(!status);
    status = map(section, GetCurrentProcess(), &address, 0, 0, NULL, &size, 2, 0, protection);
    CHECK((unsigned long)status == 0xc000001f);
    status = map(section, GetCurrentProcess(), &address, 0, 0, NULL, &size, 2, MEM_RESERVE, protection);
    if (status) fprintf(stderr, "NtMapViewOfSection(MEM_RESERVE) status %#lx\n", (unsigned long)status);
    CHECK(!status && size == capacity);
    view = address;
    CHECK(CloseHandle(section));
    CHECK(file_size(file) == 8192);
    expect_state(address, MEM_COMMIT);
    expect_state((const void *)(view + 8192), MEM_RESERVE);

    resize_file(file, 12288);
    CHECK(view[8192] == 0);
    expect_state((const void *)(view + 8192), MEM_COMMIT);
    expect_state((const void *)(view + 12288), MEM_RESERVE);
    resize_file(file, 28672);
    if (write_view) view[24576] = 0x61;
    else CHECK(view[24576] == 0);

    /* Commit beyond EOF, across a host-page boundary on Apple Silicon. */
    CHECK(VirtualAlloc((void *)(view + 28672), 12288, MEM_COMMIT, protection) == view + 28672);
    CHECK(file_size(file) >= 40960 && file_size(file) < capacity);
    expect_state((const void *)(view + 36864), MEM_COMMIT);
    expect_state((const void *)(view + 65536), MEM_RESERVE);
    if (write_view) view[36864] = 0x63;
    seek_to(file, 49152);
    CHECK(WriteFile(file, &value, 1, &count, NULL) && count == 1);
    CHECK(view[49152] == value);
    CHECK(FlushViewOfFile(address, 49153));
    CHECK(UnmapViewOfFile(address));
    CHECK(CloseHandle(file));

    file = open_file(path, OPEN_EXISTING);
    if (write_view)
    {
        verify_byte(file, 24576, 0x61);
        verify_byte(file, 36864, 0x63);
    }
    verify_byte(file, 49152, 0x62);
    CHECK(CloseHandle(file));
    CHECK(DeleteFileA(path));
    printf("PASS NT reserved view: %llu MiB, %s view, %s section, EOF growth and commit\n",
            (unsigned long long)(capacity >> 20), write_view ? "read/write" : "read-only",
            attributes == SEC_RESERVE ? "SEC_RESERVE" : "SEC_COMMIT");
}

static void fill_value(unsigned char *bytes, unsigned int key)
{
    for (unsigned int i = 0; i < 7000; i++) bytes[i] = (unsigned char)(key * 13u + i * 7u + i / 256u);
}

static void lmdb_transactions(unsigned int flags, SIZE_T capacity)
{
    char path[MAX_PATH], lock_path[MAX_PATH + 6];
    unsigned char bytes[7000];
    MDB_env *env;
    MDB_txn *txn;
    MDB_dbi db;
    MDB_val value = {sizeof(bytes), bytes};
    unsigned int key_i;
    MDB_val key = {sizeof(key_i), &key_i};
    const unsigned int batches = 8, batch_size = 12;

    temp_name(path);
    MDB_CHECK(mdb_env_create(&env));
    MDB_CHECK(mdb_env_set_mapsize(env, capacity));
    MDB_CHECK(mdb_env_open(env, path, MDB_NOSUBDIR | flags, 0600));
    for (unsigned int batch = 0; batch < batches; batch++)
    {
        MDB_CHECK(mdb_txn_begin(env, NULL, 0, &txn));
        MDB_CHECK(mdb_dbi_open(txn, NULL, 0, &db));
        for (key_i = batch * batch_size; key_i < (batch + 1) * batch_size; key_i++)
        {
            fill_value(bytes, key_i);
            MDB_CHECK(mdb_put(txn, db, &key, &value, 0));
        }
        MDB_CHECK(mdb_txn_commit(txn));
    }
    MDB_CHECK(mdb_env_sync(env, 1));
    mdb_env_close(env);

    MDB_CHECK(mdb_env_create(&env));
    MDB_CHECK(mdb_env_open(env, path, MDB_NOSUBDIR | MDB_RDONLY, 0600));
    MDB_CHECK(mdb_txn_begin(env, NULL, MDB_RDONLY, &txn));
    MDB_CHECK(mdb_dbi_open(txn, NULL, 0, &db));
    for (key_i = 0; key_i < batches * batch_size; key_i++)
    {
        MDB_val read;
        fill_value(bytes, key_i);
        MDB_CHECK(mdb_get(txn, db, &key, &read));
        CHECK(read.mv_size == sizeof(bytes) && !memcmp(bytes, read.mv_data, sizeof(bytes)));
    }
    mdb_txn_abort(txn);
    mdb_env_close(env);
    snprintf(lock_path, sizeof(lock_path), "%s-lock", path);
    CHECK(DeleteFileA(lock_path));
    CHECK(DeleteFileA(path));
    printf("PASS LMDB %s: %u transactions, %u values verified after reopen\n",
            flags & MDB_WRITEMAP ? "writable map" : "WriteFile", batches, batches * batch_size);
}

int main(int argc, char **argv)
{
    const SIZE_T mib = 1024 * 1024;
    if (argc == 2 && !strcmp(argv[1], "--lmdb-only"))
    {
        lmdb_transactions(0, 256 * mib);
        lmdb_transactions(MDB_WRITEMAP | MDB_NOMETASYNC, 2048 * mib);
        return 0;
    }
    win32_view(256 * mib, 0, 0);
    win32_view(2048 * mib, SEC_RESERVE, 8192);
    reserved_view(256 * mib, SEC_RESERVE, TRUE);
    reserved_view(2048 * mib, SEC_RESERVE, FALSE);
    reserved_view(256 * mib, SEC_COMMIT, TRUE);
    lmdb_transactions(0, 256 * mib);
    /* This LMDB revision skips opening the synchronous metadata handle in WRITEMAP mode. */
    lmdb_transactions(MDB_WRITEMAP | MDB_NOMETASYNC, 2048 * mib);
    return 0;
}
