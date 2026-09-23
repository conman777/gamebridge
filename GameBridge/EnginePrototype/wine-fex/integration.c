/*
 * Bounded x64 Windows integration acceptance fixture for Wine/FEX/DXMT.
 * It intentionally uses Win32 and COM entry points directly and has no CRT.
 */
#define INITGUID
#define COBJMACROS
#include <windows.h>
#include <d3d11.h>
#include <dxgi.h>
#include "shaders.h"

#define IPC_MAGIC 0x47424950u
#define IPC_VERSION 1u
#define IPC_READY 1
#define IPC_DONE 2
#define IPC_TIMEOUT_MS 10000u
#define THREAD_TIMEOUT_MS 5000u
#define WINDOW_LIFETIME_MS 15000u
#define WINDOW_HARD_LIMIT_MS 20000u
#define FRAME_WIDTH 320u
#define FRAME_HEIGHT 240u

struct ipc_block {
    DWORD magic;
    DWORD version;
    DWORD parent_pid;
    DWORD child_pid;
    ULONGLONG challenge;
    ULONGLONG response;
    volatile LONG state;
};

struct vertex {
    float x, y, r, g, b, a;
};

typedef HRESULT (WINAPI *create_device_and_swap_chain_fn)(
    IDXGIAdapter *, D3D_DRIVER_TYPE, HMODULE, UINT,
    const D3D_FEATURE_LEVEL *, UINT, UINT,
    const DXGI_SWAP_CHAIN_DESC *, IDXGISwapChain **,
    ID3D11Device **, D3D_FEATURE_LEVEL *, ID3D11DeviceContext **);

static HANDLE stdout_handle(void) {
    return GetStdHandle(STD_OUTPUT_HANDLE);
}

static void write_bytes(const char *text, DWORD length) {
    DWORD written;
    HANDLE out = stdout_handle();
    while (length != 0 && out != NULL && out != INVALID_HANDLE_VALUE) {
        written = 0;
        if (!WriteFile(out, text, length, &written, NULL) || written == 0) return;
        text += written;
        length -= written;
    }
}

static void write_text(const char *text) {
    DWORD length = 0;
    while (length < 4096u && text[length] != 0) ++length;
    write_bytes(text, length);
}

static void write_hex32(DWORD value) {
    static const char digits[] = "0123456789abcdef";
    char output[8];
    DWORD i;
    for (i = 0; i < 8; ++i) {
        output[7 - i] = digits[value & 15u];
        value >>= 4;
    }
    write_bytes(output, 8);
}

static void stage_begin(const char *stage) {
    write_text("GAMEBRIDGE_STAGE_BEGIN stage=");
    write_text(stage);
    write_text("\n");
}

static void stage_pass(const char *stage) {
    write_text("GAMEBRIDGE_STAGE_PASS stage=");
    write_text(stage);
    write_text("\n");
}

__declspec(noreturn) static void fatal(const char *stage, DWORD code, DWORD detail) {
    write_text("GAMEBRIDGE_STAGE_FAIL stage=");
    write_text(stage);
    write_text(" code=0x");
    write_hex32(code);
    write_text(" detail=0x");
    write_hex32(detail);
    write_text("\n");
    ExitProcess(code == 0 ? 255u : code);
}

static int text_equal(const char *a, const char *b) {
    DWORD i = 0;
    while (a[i] != 0 && b[i] != 0) {
        if (a[i] != b[i]) return 0;
        ++i;
    }
    return a[i] == b[i];
}

static int next_arg(const char **cursor, char *output, DWORD capacity) {
    const char *p = *cursor;
    DWORD length = 0;
    int quoted = 0;
    while (*p == ' ' || *p == '\t') ++p;
    if (*p == 0) return 0;
    while (*p != 0) {
        if (*p == '"') {
            quoted = !quoted;
            ++p;
            continue;
        }
        if (!quoted && (*p == ' ' || *p == '\t')) break;
        if (length + 1u >= capacity) return -1;
        output[length++] = *p++;
    }
    if (quoted) return -1;
    output[length] = 0;
    while (*p == ' ' || *p == '\t') ++p;
    *cursor = p;
    return 1;
}

static int parse_hex64(const char *text, DWORD max_digits, ULONGLONG *value) {
    DWORD count = 0;
    ULONGLONG result = 0;
    while (*text != 0) {
        unsigned digit;
        char ch = *text++;
        if (ch >= '0' && ch <= '9') digit = (unsigned)(ch - '0');
        else if (ch >= 'a' && ch <= 'f') digit = (unsigned)(ch - 'a') + 10u;
        else if (ch >= 'A' && ch <= 'F') digit = (unsigned)(ch - 'A') + 10u;
        else return 0;
        if (++count > max_digits) return 0;
        result = (result << 4) | digit;
    }
    if (count == 0) return 0;
    *value = result;
    return 1;
}

static int append_char(char *buffer, DWORD capacity, DWORD *length, char value) {
    if (*length + 1u >= capacity) return 0;
    buffer[(*length)++] = value;
    buffer[*length] = 0;
    return 1;
}

static int append_text(char *buffer, DWORD capacity, DWORD *length, const char *text) {
    while (*text != 0) {
        if (!append_char(buffer, capacity, length, *text++)) return 0;
    }
    return 1;
}

static int append_hex(char *buffer, DWORD capacity, DWORD *length,
                      ULONGLONG value, DWORD digits) {
    static const char hex[] = "0123456789abcdef";
    DWORD i;
    for (i = 0; i < digits; ++i) {
        DWORD shift = (digits - i - 1u) * 4u;
        if (!append_char(buffer, capacity, length, hex[(value >> shift) & 15u])) return 0;
    }
    return 1;
}

static int build_object_name(char *buffer, DWORD capacity, const char *kind,
                             DWORD parent_pid, ULONGLONG nonce) {
    DWORD length = 0;
    buffer[0] = 0;
    return append_text(buffer, capacity, &length, "Local\\GameBridgeWineFex_") &&
           append_text(buffer, capacity, &length, kind) &&
           append_char(buffer, capacity, &length, '_') &&
           append_hex(buffer, capacity, &length, parent_pid, 8) &&
           append_char(buffer, capacity, &length, '_') &&
           append_hex(buffer, capacity, &length, nonce, 16);
}

static ULONGLONG rotate_left64(ULONGLONG value, DWORD amount) {
    return (value << amount) | (value >> (64u - amount));
}

static ULONGLONG ipc_response(ULONGLONG challenge, DWORD child_pid) {
    return rotate_left64(challenge ^ 0xd6e8feb86659fd93ULL, 17u) ^
           ((ULONGLONG)child_pid << 32) ^ child_pid;
}

static void child_ipc(DWORD parent_pid, ULONGLONG nonce) {
    char map_name[128], event_name[128];
    HANDLE mapping, event;
    struct ipc_block *block;
    DWORD child_pid = GetCurrentProcessId();

    stage_begin("process_ipc_child");
    if (!build_object_name(map_name, sizeof(map_name), "Map", parent_pid, nonce) ||
        !build_object_name(event_name, sizeof(event_name), "Event", parent_pid, nonce))
        fatal("process_ipc_child", 21, ERROR_BUFFER_OVERFLOW);

    mapping = OpenFileMappingA(FILE_MAP_ALL_ACCESS, FALSE, map_name);
    if (mapping == NULL) fatal("process_ipc_child", 22, GetLastError());
    block = (struct ipc_block *)MapViewOfFile(mapping, FILE_MAP_ALL_ACCESS, 0, 0,
                                               sizeof(struct ipc_block));
    if (block == NULL) fatal("process_ipc_child", 23, GetLastError());
    event = OpenEventA(EVENT_MODIFY_STATE | SYNCHRONIZE, FALSE, event_name);
    if (event == NULL) fatal("process_ipc_child", 24, GetLastError());

    if (block->magic != IPC_MAGIC || block->version != IPC_VERSION ||
        block->parent_pid != parent_pid || block->challenge == 0 ||
        block->state != IPC_READY || child_pid == parent_pid)
        fatal("process_ipc_child", 25, block->state);

    block->child_pid = child_pid;
    block->response = ipc_response(block->challenge, child_pid);
    InterlockedExchange(&block->state, IPC_DONE);
    if (!SetEvent(event)) fatal("process_ipc_child", 26, GetLastError());
    stage_pass("process_ipc_child");
    CloseHandle(event);
    UnmapViewOfFile(block);
    CloseHandle(mapping);
    ExitProcess(0);
}

static void terminate_child(HANDLE process) {
    DWORD wait_result, error;
    if (process == NULL) fatal("process_ipc_cleanup", 43, ERROR_INVALID_HANDLE);

    wait_result = WaitForSingleObject(process, 0);
    if (wait_result == WAIT_OBJECT_0) return;
    if (wait_result == WAIT_FAILED)
        fatal("process_ipc_cleanup", 44, GetLastError());

    if (!TerminateProcess(process, 199u)) {
        error = GetLastError();
        /* The child may have exited between the zero-time wait and termination. */
        wait_result = WaitForSingleObject(process, 0);
        if (wait_result == WAIT_OBJECT_0) return;
        fatal("process_ipc_cleanup", 45,
              wait_result == WAIT_FAILED ? GetLastError() : error);
    }
    wait_result = WaitForSingleObject(process, 1000u);
    if (wait_result != WAIT_OBJECT_0)
        fatal("process_ipc_cleanup", 46,
              wait_result == WAIT_FAILED ? GetLastError() : wait_result);
}

static void test_process_ipc(void) {
    char map_name[128], event_name[128];
    /* Keep large command buffers off the stack in this CRT-free executable. */
    static char executable[32768], command[32768];
    DWORD command_length = 0, executable_length, parent_pid, object_error;
    LARGE_INTEGER counter;
    ULONGLONG nonce;
    HANDLE mapping = NULL, event = NULL, waits[2];
    struct ipc_block *block = NULL;
    STARTUPINFOA startup;
    PROCESS_INFORMATION process;
    DWORD wait_result, exit_code = STILL_ACTIVE;
    DWORD i;

    stage_begin("process_ipc");
    parent_pid = GetCurrentProcessId();
    counter.QuadPart = 0;
    QueryPerformanceCounter(&counter);
    nonce = (ULONGLONG)counter.QuadPart ^ (GetTickCount64() << 19) ^
            ((ULONGLONG)parent_pid << 37) ^ 0xa0761d6478bd642fULL;
    if (nonce == 0) nonce = 1;
    if (!build_object_name(map_name, sizeof(map_name), "Map", parent_pid, nonce) ||
        !build_object_name(event_name, sizeof(event_name), "Event", parent_pid, nonce))
        fatal("process_ipc", 31, ERROR_BUFFER_OVERFLOW);

    mapping = CreateFileMappingA(INVALID_HANDLE_VALUE, NULL, PAGE_READWRITE, 0,
                                 sizeof(struct ipc_block), map_name);
    object_error = GetLastError();
    if (mapping == NULL || object_error == ERROR_ALREADY_EXISTS)
        fatal("process_ipc", 32, mapping == NULL ? object_error : ERROR_ALREADY_EXISTS);
    block = (struct ipc_block *)MapViewOfFile(mapping, FILE_MAP_ALL_ACCESS, 0, 0,
                                               sizeof(struct ipc_block));
    if (block == NULL) fatal("process_ipc", 33, GetLastError());
    event = CreateEventA(NULL, FALSE, FALSE, event_name);
    object_error = GetLastError();
    if (event == NULL || object_error == ERROR_ALREADY_EXISTS)
        fatal("process_ipc", 34, event == NULL ? object_error : ERROR_ALREADY_EXISTS);

    for (i = 0; i < sizeof(*block); ++i) ((volatile BYTE *)block)[i] = 0;
    block->magic = IPC_MAGIC;
    block->version = IPC_VERSION;
    block->parent_pid = parent_pid;
    block->challenge = nonce ^ 0xe7037ed1a0b428dbULL;
    if (block->challenge == 0) block->challenge = 0x9e3779b97f4a7c15ULL;
    InterlockedExchange(&block->state, IPC_READY);

    executable_length = GetModuleFileNameA(NULL, executable, sizeof(executable));
    if (executable_length == 0 || executable_length >= sizeof(executable) - 1u)
        fatal("process_ipc", 35, GetLastError());
    for (i = 0; i < executable_length; ++i)
        if (executable[i] == '"') fatal("process_ipc", 36, ERROR_INVALID_NAME);

    command[0] = 0;
    if (!append_char(command, sizeof(command), &command_length, '"') ||
        !append_text(command, sizeof(command), &command_length, executable) ||
        !append_text(command, sizeof(command), &command_length, "\" --child ") ||
        !append_hex(command, sizeof(command), &command_length, parent_pid, 8) ||
        !append_char(command, sizeof(command), &command_length, ' ') ||
        !append_hex(command, sizeof(command), &command_length, nonce, 16))
        fatal("process_ipc", 37, ERROR_BUFFER_OVERFLOW);

    for (i = 0; i < sizeof(startup); ++i) ((BYTE *)&startup)[i] = 0;
    for (i = 0; i < sizeof(process); ++i) ((BYTE *)&process)[i] = 0;
    startup.cb = sizeof(startup);
    if (!CreateProcessA(executable, command, NULL, NULL, FALSE, 0, NULL, NULL,
                        &startup, &process))
        fatal("process_ipc", 38, GetLastError());

    waits[0] = event;
    waits[1] = process.hProcess;
    wait_result = WaitForMultipleObjects(2, waits, FALSE, IPC_TIMEOUT_MS);
    if (wait_result != WAIT_OBJECT_0) {
        DWORD detail = wait_result == WAIT_FAILED ? GetLastError() : wait_result;
        terminate_child(process.hProcess);
        fatal("process_ipc", 39, detail);
    }
    if (block->state != IPC_DONE || block->child_pid != process.dwProcessId ||
        block->child_pid == parent_pid ||
        block->response != ipc_response(block->challenge, block->child_pid)) {
        terminate_child(process.hProcess);
        fatal("process_ipc", 40, block->state);
    }
    wait_result = WaitForSingleObject(process.hProcess, THREAD_TIMEOUT_MS);
    if (wait_result != WAIT_OBJECT_0) {
        DWORD detail = wait_result == WAIT_FAILED ? GetLastError() : wait_result;
        terminate_child(process.hProcess);
        fatal("process_ipc", 41, detail);
    }
    if (!GetExitCodeProcess(process.hProcess, &exit_code) || exit_code != 0)
        fatal("process_ipc", 42, exit_code);

    CloseHandle(process.hThread);
    CloseHandle(process.hProcess);
    CloseHandle(event);
    UnmapViewOfFile(block);
    CloseHandle(mapping);
    stage_pass("process_ipc");
}

static DWORD tls_index;
static HANDLE tls_event;
static volatile LONG tls_worker_ok;
static DWORD tls_parent_thread_id;
static const ULONG_PTR tls_main_value = (ULONG_PTR)0x1133557799bbddffULL;
static const ULONG_PTR tls_worker_value = (ULONG_PTR)0xffeeddccbbaa6644ULL;
static const ULONG_PTR tls_worker_cookie = (ULONG_PTR)0x2468ace0u;

static DWORD WINAPI tls_worker(void *unused) {
    if ((ULONG_PTR)unused != tls_worker_cookie ||
        GetCurrentThreadId() == tls_parent_thread_id) return 50;
    SetLastError(ERROR_SUCCESS);
    if (TlsGetValue(tls_index) != NULL || GetLastError() != ERROR_SUCCESS) return 51;
    if (!TlsSetValue(tls_index, (void *)tls_worker_value)) return 52;
    if ((ULONG_PTR)TlsGetValue(tls_index) != tls_worker_value) return 53;
    InterlockedExchange(&tls_worker_ok, 1);
    if (!SetEvent(tls_event)) return 54;
    return 0x2du;
}

static void test_tls_thread(void) {
    HANDLE thread;
    HANDLE waits[2];
    DWORD wait_result, thread_exit;

    stage_begin("tls_worker");
    tls_index = TlsAlloc();
    if (tls_index == TLS_OUT_OF_INDEXES) fatal("tls_worker", 55, GetLastError());
    if (!TlsSetValue(tls_index, (void *)tls_main_value))
        fatal("tls_worker", 56, GetLastError());
    tls_event = CreateEventA(NULL, FALSE, FALSE, NULL);
    if (tls_event == NULL) fatal("tls_worker", 57, GetLastError());
    tls_worker_ok = 0;
    tls_parent_thread_id = GetCurrentThreadId();
    thread = CreateThread(NULL, 0, tls_worker, (void *)tls_worker_cookie, 0, NULL);
    if (thread == NULL) fatal("tls_worker", 58, GetLastError());

    waits[0] = tls_event;
    waits[1] = thread;
    wait_result = WaitForMultipleObjects(2, waits, FALSE, THREAD_TIMEOUT_MS);
    if (wait_result != WAIT_OBJECT_0)
        fatal("tls_worker", 59,
              wait_result == WAIT_FAILED ? GetLastError() : wait_result);
    wait_result = WaitForSingleObject(thread, THREAD_TIMEOUT_MS);
    if (wait_result != WAIT_OBJECT_0 ||
        !GetExitCodeThread(thread, &thread_exit) || thread_exit != 0x2du ||
        tls_worker_ok != 1 || (ULONG_PTR)TlsGetValue(tls_index) != tls_main_value)
        fatal("tls_worker", 60, wait_result);

    CloseHandle(thread);
    CloseHandle(tls_event);
    if (!TlsFree(tls_index)) fatal("tls_worker", 61, GetLastError());
    stage_pass("tls_worker");
}

static volatile BYTE *protected_address;
static volatile LONG protected_fault_seen;
static volatile LONG protected_fault_valid;

__attribute__((noinline)) static void write_protected_page(volatile BYTE *address) {
    *address = 0x5au;
}

static int protected_write_filter(EXCEPTION_POINTERS *info) {
    protected_fault_seen = 1;
    if (info != NULL && info->ExceptionRecord != NULL &&
        info->ExceptionRecord->ExceptionCode == EXCEPTION_ACCESS_VIOLATION &&
        info->ExceptionRecord->NumberParameters >= 2 &&
        info->ExceptionRecord->ExceptionInformation[0] == 1 &&
        info->ExceptionRecord->ExceptionInformation[1] == (ULONG_PTR)protected_address) {
        protected_fault_valid = 1;
        return EXCEPTION_EXECUTE_HANDLER;
    }
    if (info != NULL && info->ExceptionRecord != NULL &&
        info->ExceptionRecord->ExceptionCode == EXCEPTION_ACCESS_VIOLATION)
        return EXCEPTION_EXECUTE_HANDLER;
    return EXCEPTION_CONTINUE_SEARCH;
}

static void test_protected_page(void) {
    SYSTEM_INFO system_info;
    BYTE *pages;
    DWORD old_protect, ignored;
    MEMORY_BASIC_INFORMATION first, second;
    DWORD i;

    stage_begin("protected_page");
    GetSystemInfo(&system_info);
    if (system_info.dwPageSize != 4096u) fatal("protected_page", 70, system_info.dwPageSize);
    pages = (BYTE *)VirtualAlloc(NULL, 8192u, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
    if (pages == NULL) fatal("protected_page", 71, GetLastError());
    for (i = 0; i < sizeof(first); ++i) ((BYTE *)&first)[i] = 0;
    for (i = 0; i < sizeof(second); ++i) ((BYTE *)&second)[i] = 0;
    pages[0] = 0x31;
    pages[4096] = 0x42;
    if (!VirtualProtect(pages, 4096u, PAGE_READONLY, &old_protect))
        fatal("protected_page", 72, GetLastError());
    if (VirtualQuery(pages, &first, sizeof(first)) != sizeof(first) ||
        VirtualQuery(pages + 4096, &second, sizeof(second)) != sizeof(second) ||
        first.BaseAddress != pages || first.RegionSize != 4096u ||
        first.Protect != PAGE_READONLY || second.BaseAddress != pages + 4096u ||
        second.RegionSize < 4096u || second.Protect != PAGE_READWRITE)
        fatal("protected_page", 73, first.Protect ^ (second.Protect << 16));

    /* Negative control: the adjacent committed page must remain writable. */
    pages[4096] = 0x7c;
    if (pages[4096] != 0x7c) fatal("protected_page", 74, pages[4096]);

    protected_address = pages;
    protected_fault_seen = 0;
    protected_fault_valid = 0;
    __try {
        write_protected_page(pages);
    } __except (protected_write_filter(GetExceptionInformation())) {
        /* The filter records the exact write access and fault address. */
    }
    if (!protected_fault_seen || !protected_fault_valid || pages[0] != 0x31 ||
        pages[4096] != 0x7c)
        fatal("protected_page", 75,
              ((DWORD)protected_fault_seen << 1) | (DWORD)protected_fault_valid);
    pages[4097] = 0xa5;
    if (pages[4097] != 0xa5) fatal("protected_page", 76, pages[4097]);

    if (!VirtualProtect(pages, 4096u, PAGE_READWRITE, &ignored) ||
        !VirtualFree(pages, 0, MEM_RELEASE))
        fatal("protected_page", 77, GetLastError());
    stage_pass("protected_page");
}

static volatile LONG window_destroyed;
static volatile LONG window_timer_closed;

static LRESULT CALLBACK integration_window_proc(HWND window, UINT message,
                                                WPARAM wparam, LPARAM lparam) {
    (void)lparam;
    if (message == WM_TIMER && wparam == 1u) {
        KillTimer(window, 1u);
        InterlockedExchange(&window_timer_closed, 1);
        DestroyWindow(window);
        return 0;
    }
    if (message == WM_CLOSE) {
        DestroyWindow(window);
        return 0;
    }
    if (message == WM_DESTROY) {
        InterlockedExchange(&window_destroyed, 1);
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcA(window, message, wparam, lparam);
}

static void draw_triangle(ID3D11DeviceContext *context,
                          ID3D11RenderTargetView *rtv) {
    const float clear[4] = {0.0f, 0.0f, 0.0f, 1.0f};
    ID3D11DeviceContext_OMSetRenderTargets(context, 1, &rtv, NULL);
    ID3D11DeviceContext_ClearRenderTargetView(context, rtv, clear);
    ID3D11DeviceContext_Draw(context, 3, 0);
}

static void test_graphics(void) {
    static const char class_name[] = "GameBridgeWineFexIntegration";
    WNDCLASSA window_class;
    HINSTANCE instance = GetModuleHandleA(NULL);
    HWND window;
    HMODULE d3d_library;
    create_device_and_swap_chain_fn create;
    DXGI_SWAP_CHAIN_DESC swap_desc;
    IDXGISwapChain *swap_chain = NULL;
    ID3D11Device *device = NULL;
    ID3D11DeviceContext *context = NULL;
    ID3D11Texture2D *back_buffer = NULL, *staging = NULL;
    ID3D11RenderTargetView *rtv = NULL;
    ID3D11VertexShader *vs = NULL;
    ID3D11PixelShader *ps = NULL;
    ID3D11InputLayout *layout = NULL;
    ID3D11Buffer *vertex_buffer = NULL;
    D3D_FEATURE_LEVEL requested = D3D_FEATURE_LEVEL_11_0, obtained;
    D3D11_TEXTURE2D_DESC texture_desc;
    D3D11_INPUT_ELEMENT_DESC input[2];
    struct vertex vertices[3] = {
        {-0.8f, -0.8f, 1, 0, 0, 1},
        { 0.0f,  0.8f, 0, 1, 0, 1},
        { 0.8f, -0.8f, 0, 0, 1, 1}
    };
    D3D11_BUFFER_DESC buffer_desc;
    D3D11_SUBRESOURCE_DATA initial;
    D3D11_VIEWPORT viewport;
    D3D11_MAPPED_SUBRESOURCE mapped;
    UINT stride = sizeof(struct vertex), offset = 0;
    HRESULT hr;
    MSG message;
    ULONGLONG started, elapsed;
    DWORD frames = 0, i;
    int readback_ok = 0, running = 1, hard_timeout = 0;

    stage_begin("d3d11_swapchain");
    for (i = 0; i < sizeof(window_class); ++i) ((BYTE *)&window_class)[i] = 0;
    window_class.style = CS_OWNDC;
    window_class.lpfnWndProc = integration_window_proc;
    window_class.hInstance = instance;
    window_class.hCursor = LoadCursorA(NULL, IDC_ARROW);
    window_class.lpszClassName = class_name;
    if (!RegisterClassA(&window_class)) fatal("d3d11_swapchain", 80, GetLastError());
    window_destroyed = 0;
    window_timer_closed = 0;
    window = CreateWindowExA(0, class_name, "GameBridge Wine/FEX/DXMT Integration",
                             WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                             CW_USEDEFAULT, CW_USEDEFAULT, 640, 480,
                             NULL, NULL, instance, NULL);
    if (window == NULL) fatal("d3d11_swapchain", 81, GetLastError());
    ShowWindow(window, SW_SHOW);
    UpdateWindow(window);

    d3d_library = LoadLibraryA("d3d11.dll");
    if (d3d_library == NULL) fatal("d3d11_swapchain", 82, GetLastError());
    create = (create_device_and_swap_chain_fn)GetProcAddress(
        d3d_library, "D3D11CreateDeviceAndSwapChain");
    if (create == NULL) fatal("d3d11_swapchain", 83, GetLastError());

    for (i = 0; i < sizeof(swap_desc); ++i) ((BYTE *)&swap_desc)[i] = 0;
    swap_desc.BufferDesc.Width = FRAME_WIDTH;
    swap_desc.BufferDesc.Height = FRAME_HEIGHT;
    swap_desc.BufferDesc.RefreshRate.Numerator = 60;
    swap_desc.BufferDesc.RefreshRate.Denominator = 1;
    swap_desc.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    swap_desc.SampleDesc.Count = 1;
    swap_desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    swap_desc.BufferCount = 2;
    swap_desc.OutputWindow = window;
    swap_desc.Windowed = TRUE;
    swap_desc.SwapEffect = DXGI_SWAP_EFFECT_DISCARD;
    hr = create(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, &requested, 1,
                D3D11_SDK_VERSION, &swap_desc, &swap_chain, &device, &obtained,
                &context);
    if (FAILED(hr)) fatal("d3d11_swapchain", 84, (DWORD)hr);
    if (obtained < D3D_FEATURE_LEVEL_11_0) fatal("d3d11_swapchain", 85, obtained);
    hr = IDXGISwapChain_GetBuffer(swap_chain, 0, &IID_ID3D11Texture2D,
                                  (void **)&back_buffer);
    if (FAILED(hr)) fatal("d3d11_swapchain", 86, (DWORD)hr);
    hr = ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)back_buffer,
                                             NULL, &rtv);
    if (FAILED(hr)) fatal("d3d11_swapchain", 87, (DWORD)hr);

    ID3D11Texture2D_GetDesc(back_buffer, &texture_desc);
    if (texture_desc.Width != FRAME_WIDTH || texture_desc.Height != FRAME_HEIGHT ||
        texture_desc.Format != DXGI_FORMAT_R8G8B8A8_UNORM ||
        texture_desc.SampleDesc.Count != 1)
        fatal("d3d11_swapchain", 98, texture_desc.Format);
    texture_desc.Usage = D3D11_USAGE_STAGING;
    texture_desc.BindFlags = 0;
    texture_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    texture_desc.MiscFlags = 0;
    hr = ID3D11Device_CreateTexture2D(device, &texture_desc, NULL, &staging);
    if (FAILED(hr)) fatal("d3d11_swapchain", 88, (DWORD)hr);
    hr = ID3D11Device_CreateVertexShader(device, triangle_vs_dxbc,
                                         triangle_vs_dxbc_size, NULL, &vs);
    if (FAILED(hr)) fatal("d3d11_swapchain", 89, (DWORD)hr);
    hr = ID3D11Device_CreatePixelShader(device, triangle_ps_dxbc,
                                        triangle_ps_dxbc_size, NULL, &ps);
    if (FAILED(hr)) fatal("d3d11_swapchain", 90, (DWORD)hr);

    input[0].SemanticName = "POS";
    input[0].SemanticIndex = 0;
    input[0].Format = DXGI_FORMAT_R32G32_FLOAT;
    input[0].InputSlot = 0;
    input[0].AlignedByteOffset = 0;
    input[0].InputSlotClass = D3D11_INPUT_PER_VERTEX_DATA;
    input[0].InstanceDataStepRate = 0;
    input[1].SemanticName = "COL";
    input[1].SemanticIndex = 0;
    input[1].Format = DXGI_FORMAT_R32G32B32A32_FLOAT;
    input[1].InputSlot = 0;
    input[1].AlignedByteOffset = 8;
    input[1].InputSlotClass = D3D11_INPUT_PER_VERTEX_DATA;
    input[1].InstanceDataStepRate = 0;
    hr = ID3D11Device_CreateInputLayout(device, input, 2, triangle_vs_dxbc,
                                        triangle_vs_dxbc_size, &layout);
    if (FAILED(hr)) fatal("d3d11_swapchain", 91, (DWORD)hr);

    buffer_desc.ByteWidth = sizeof(vertices);
    buffer_desc.Usage = D3D11_USAGE_DEFAULT;
    buffer_desc.BindFlags = D3D11_BIND_VERTEX_BUFFER;
    buffer_desc.CPUAccessFlags = 0;
    buffer_desc.MiscFlags = 0;
    buffer_desc.StructureByteStride = 0;
    initial.pSysMem = vertices;
    initial.SysMemPitch = 0;
    initial.SysMemSlicePitch = 0;
    hr = ID3D11Device_CreateBuffer(device, &buffer_desc, &initial, &vertex_buffer);
    if (FAILED(hr)) fatal("d3d11_swapchain", 92, (DWORD)hr);

    viewport.TopLeftX = 0;
    viewport.TopLeftY = 0;
    viewport.Width = (float)FRAME_WIDTH;
    viewport.Height = (float)FRAME_HEIGHT;
    viewport.MinDepth = 0;
    viewport.MaxDepth = 1;
    ID3D11DeviceContext_IASetInputLayout(context, layout);
    ID3D11DeviceContext_IASetVertexBuffers(context, 0, 1, &vertex_buffer,
                                           &stride, &offset);
    ID3D11DeviceContext_IASetPrimitiveTopology(
        context, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11DeviceContext_VSSetShader(context, vs, NULL, 0);
    ID3D11DeviceContext_PSSetShader(context, ps, NULL, 0);
    ID3D11DeviceContext_RSSetViewports(context, 1, &viewport);

    draw_triangle(context, rtv);
    ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)staging,
                                     (ID3D11Resource *)back_buffer);
    for (i = 0; i < sizeof(mapped); ++i) ((BYTE *)&mapped)[i] = 0;
    hr = ID3D11DeviceContext_Map(context, (ID3D11Resource *)staging, 0,
                                 D3D11_MAP_READ, 0, &mapped);
    if (FAILED(hr)) fatal("d3d11_swapchain", 93, (DWORD)hr);
    if (mapped.pData != NULL && mapped.RowPitch >= FRAME_WIDTH * 4u) {
        const BYTE *pixels = (const BYTE *)mapped.pData;
        const BYTE *center = pixels + 120u * mapped.RowPitch + 160u * 4u;
        const BYTE *left = pixels + 150u * mapped.RowPitch + 100u * 4u;
        const BYTE *right = pixels + 150u * mapped.RowPitch + 220u * 4u;
        const BYTE *background = pixels;
        readback_ok = center[3] == 255 && center[0] > 35 && center[1] > 80 &&
                      center[2] > 35 && left[3] == 255 && left[0] > left[1] &&
                      left[0] > left[2] && right[3] == 255 &&
                      right[2] > right[0] && right[2] > right[1] &&
                      background[0] == 0 && background[1] == 0 &&
                      background[2] == 0 && background[3] == 255;
    }
    ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)staging, 0);
    if (!readback_ok) fatal("d3d11_swapchain", 94, mapped.RowPitch);

    started = GetTickCount64();
    if (SetTimer(window, 1u, WINDOW_LIFETIME_MS, NULL) == 0)
        fatal("d3d11_swapchain", 95, GetLastError());
    while (running) {
        while (PeekMessageA(&message, NULL, 0, 0, PM_REMOVE)) {
            if (GetTickCount64() - started > WINDOW_HARD_LIMIT_MS) {
                hard_timeout = 1;
                if (IsWindow(window)) DestroyWindow(window);
                running = 0;
                break;
            }
            if (message.message == WM_QUIT) {
                running = 0;
                break;
            }
            TranslateMessage(&message);
            DispatchMessageA(&message);
        }
        if (!running) break;
        if (GetTickCount64() - started > WINDOW_HARD_LIMIT_MS) {
            hard_timeout = 1;
            DestroyWindow(window);
            break;
        }
        draw_triangle(context, rtv);
        hr = IDXGISwapChain_Present(swap_chain, 0, 0);
        if (FAILED(hr)) fatal("d3d11_swapchain", 96, (DWORD)hr);
        ++frames;
        Sleep(16u);
    }
    elapsed = GetTickCount64() - started;
    if (!window_destroyed && IsWindow(window)) DestroyWindow(window);
    if (hard_timeout || !window_destroyed || !window_timer_closed || frames == 0 ||
        elapsed < WINDOW_LIFETIME_MS || elapsed > WINDOW_HARD_LIMIT_MS)
        fatal("d3d11_swapchain", 97, frames);

    ID3D11DeviceContext_ClearState(context);
    ID3D11Buffer_Release(vertex_buffer);
    ID3D11InputLayout_Release(layout);
    ID3D11PixelShader_Release(ps);
    ID3D11VertexShader_Release(vs);
    ID3D11Texture2D_Release(staging);
    ID3D11RenderTargetView_Release(rtv);
    ID3D11Texture2D_Release(back_buffer);
    IDXGISwapChain_Release(swap_chain);
    ID3D11DeviceContext_Release(context);
    ID3D11Device_Release(device);
    FreeLibrary(d3d_library);
    UnregisterClassA(class_name, instance);
    stage_pass("d3d11_swapchain");
}

void entry(void) {
    const char *cursor = GetCommandLineA();
    static char executable[32768];
    char mode[64], parent_text[32], nonce_text[32], extra[4];
    int result;
    ULONGLONG parsed_parent, parsed_nonce;

    result = next_arg(&cursor, executable, sizeof(executable));
    if (result != 1) fatal("arguments", 10, ERROR_INVALID_PARAMETER);
    result = next_arg(&cursor, mode, sizeof(mode));
    if (result == 0) {
        test_process_ipc();
        test_tls_thread();
        test_protected_page();
        test_graphics();
        write_text("GAMEBRIDGE_FIXTURE_PASS cpu_api=1 graphics_api=1 runtime_provider=UNVERIFIED\n");
        ExitProcess(0);
    }
    if (result < 0) fatal("arguments", 11, ERROR_BUFFER_OVERFLOW);
    if (text_equal(mode, "--cpu-only")) {
        if (next_arg(&cursor, extra, sizeof(extra)) != 0)
            fatal("arguments", 12, ERROR_INVALID_PARAMETER);
        test_process_ipc();
        test_tls_thread();
        test_protected_page();
        write_text("GAMEBRIDGE_CPU_ONLY_DIAGNOSTIC_PASS cpu=1 graphics=SKIPPED overall=INCOMPLETE\n");
        ExitProcess(0);
    }
    if (text_equal(mode, "--child")) {
        if (next_arg(&cursor, parent_text, sizeof(parent_text)) != 1 ||
            next_arg(&cursor, nonce_text, sizeof(nonce_text)) != 1 ||
            next_arg(&cursor, extra, sizeof(extra)) != 0 ||
            !parse_hex64(parent_text, 8, &parsed_parent) || parsed_parent == 0 ||
            !parse_hex64(nonce_text, 16, &parsed_nonce))
            fatal("arguments", 13, ERROR_INVALID_PARAMETER);
        child_ipc((DWORD)parsed_parent, parsed_nonce);
    }
    fatal("arguments", 14, ERROR_INVALID_PARAMETER);
}
