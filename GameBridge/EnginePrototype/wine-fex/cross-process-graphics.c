/*
 * Account-free, CRT-free x64 Windows diagnostic for a foreign-HWND swapchain.
 * The parent owns the window; its only child owns the D3D11 device/swapchain.
 * Successful API calls do not establish that any pixels reached the display.
 * Run only during explicitly authorized runtime validation, never as a build.
 */
#define INITGUID
#define COBJMACROS
#include <windows.h>
#include <d3d11.h>
#include <dxgi.h>

#define IPC_MAGIC 0x47424350u
#define IPC_VERSION 1u
#define STAGE_TIMEOUT_MS 10000u
#define HARD_TIMEOUT_MS 30000u
#define CLEANUP_TIMEOUT_MS 2000u
#define FRAME_COUNT 60u
#define INITIAL_WIDTH 480u
#define INITIAL_HEIGHT 320u
#define RESIZED_WIDTH 640u
#define RESIZED_HEIGHT 400u

enum command_id {
    COMMAND_INITIAL = 1,
    COMMAND_RESIZE = 2,
    COMMAND_RELEASE = 3,
    COMMAND_DESTROYED = 4
};

struct shared_block {
    DWORD magic, version, parent_pid, child_pid;
    ULONGLONG nonce, window_value;
    DWORD width, height;
    volatile LONG command;
    volatile LONG completed_command;
    DWORD failure_code, detail;
    HRESULT create_swapchain_hr, present_hr, resize_hr;
    DWORD initial_frames, resized_frames;
    DWORD resources_released, destroy_observed;
};

struct watchdog_context {
    HANDLE finished, job, child;
};

typedef HRESULT (WINAPI *create_device_fn)(
    IDXGIAdapter *, D3D_DRIVER_TYPE, HMODULE, UINT,
    const D3D_FEATURE_LEVEL *, UINT, UINT,
    ID3D11Device **, D3D_FEATURE_LEVEL *, ID3D11DeviceContext **);

static void zero_bytes(void *value, DWORD length) {
    DWORD i;
    for (i = 0; i < length; ++i) ((volatile BYTE *)value)[i] = 0;
}

static void write_bytes(const char *value, DWORD length) {
    HANDLE output = GetStdHandle(STD_OUTPUT_HANDLE);
    DWORD written;
    while (length != 0 && output != NULL && output != INVALID_HANDLE_VALUE) {
        if (!WriteFile(output, value, length, &written, NULL) || written == 0) return;
        value += written;
        length -= written;
    }
}

static void write_text(const char *value) {
    DWORD length = 0;
    while (length < 4096u && value[length] != 0) ++length;
    write_bytes(value, length);
}

static void write_hex(DWORD value) {
    static const char digits[] = "0123456789abcdef";
    char buffer[8];
    DWORD i;
    for (i = 0; i < 8u; ++i) {
        buffer[7u - i] = digits[value & 15u];
        value >>= 4;
    }
    write_bytes(buffer, sizeof(buffer));
}

static void marker(const char *stage, const char *status, DWORD detail) {
    write_text("GAMEBRIDGE_CROSS_PROCESS stage=");
    write_text(stage);
    write_text(" status=");
    write_text(status);
    write_text(" detail=0x");
    write_hex(detail);
    write_text(" display=UNVERIFIED runtime_provider=UNVERIFIED\n");
}

static int append_char(char *buffer, DWORD capacity, DWORD *length, char ch) {
    if (*length + 1u >= capacity) return 0;
    buffer[(*length)++] = ch;
    buffer[*length] = 0;
    return 1;
}

static int append_text(char *buffer, DWORD capacity, DWORD *length, const char *text) {
    while (*text != 0)
        if (!append_char(buffer, capacity, length, *text++)) return 0;
    return 1;
}

static int append_hex(char *buffer, DWORD capacity, DWORD *length,
                      ULONGLONG value, DWORD digits) {
    static const char hex[] = "0123456789abcdef";
    DWORD i;
    for (i = 0; i < digits; ++i)
        if (!append_char(buffer, capacity, length,
                         hex[(value >> ((digits - i - 1u) * 4u)) & 15u])) return 0;
    return 1;
}

static int object_name(char *buffer, const char *kind, DWORD pid, ULONGLONG nonce) {
    DWORD length = 0;
    buffer[0] = 0;
    return append_text(buffer, 128u, &length, "Local\\GameBridgeCrossProcess_") &&
           append_text(buffer, 128u, &length, kind) &&
           append_char(buffer, 128u, &length, '_') &&
           append_hex(buffer, 128u, &length, pid, 8u) &&
           append_char(buffer, 128u, &length, '_') &&
           append_hex(buffer, 128u, &length, nonce, 16u);
}

static int next_arg(const WCHAR **cursor, WCHAR *buffer, DWORD capacity) {
    const WCHAR *p = *cursor;
    DWORD length = 0;
    int quoted = 0;
    while (*p == L' ' || *p == L'\t') ++p;
    if (*p == 0) return 0;
    while (*p != 0) {
        if (*p == L'"') { quoted = !quoted; ++p; continue; }
        if (!quoted && (*p == L' ' || *p == L'\t')) break;
        if (length + 1u >= capacity) return -1;
        buffer[length++] = *p++;
    }
    if (quoted) return -1;
    buffer[length] = 0;
    while (*p == L' ' || *p == L'\t') ++p;
    *cursor = p;
    return 1;
}

static int wide_equal(const WCHAR *a, const WCHAR *b) {
    while (*a != 0 && *b != 0) if (*a++ != *b++) return 0;
    return *a == *b;
}

static int parse_hex(const WCHAR *text, DWORD max_digits, ULONGLONG *output) {
    DWORD count = 0, digit;
    ULONGLONG value = 0;
    while (*text != 0) {
        WCHAR ch = *text++;
        if (ch >= L'0' && ch <= L'9') digit = (DWORD)(ch - L'0');
        else if (ch >= L'a' && ch <= L'f') digit = (DWORD)(ch - L'a') + 10u;
        else if (ch >= L'A' && ch <= L'F') digit = (DWORD)(ch - L'A') + 10u;
        else return 0;
        if (++count > max_digits) return 0;
        value = (value << 4) | digit;
    }
    if (count == 0) return 0;
    *output = value;
    return 1;
}

static int child_command(WCHAR *buffer, DWORD capacity, const WCHAR *executable,
                          DWORD pid, ULONGLONG nonce) {
    char suffix[64];
    DWORD suffix_length = 0, length = 0, i;
    suffix[0] = 0;
    if (!append_text(suffix, sizeof(suffix), &suffix_length, " --child ") ||
        !append_hex(suffix, sizeof(suffix), &suffix_length, pid, 8u) ||
        !append_char(suffix, sizeof(suffix), &suffix_length, ' ') ||
        !append_hex(suffix, sizeof(suffix), &suffix_length, nonce, 16u)) return 0;
    buffer[length++] = L'"';
    for (i = 0; executable[i] != 0; ++i) {
        /* An explicit application name plus fixed literal arguments uses no shell. */
        if (executable[i] == L'"' || length + 1u >= capacity) return 0;
        buffer[length++] = executable[i];
    }
    if (length + 1u >= capacity) return 0;
    buffer[length++] = L'"';
    for (i = 0; i < suffix_length; ++i) {
        if (length + 1u >= capacity) return 0;
        buffer[length++] = (WCHAR)suffix[i];
    }
    buffer[length] = 0;
    return 1;
}

static LRESULT CALLBACK window_proc(HWND window, UINT message,
                                     WPARAM wparam, LPARAM lparam) {
    if (message == WM_CLOSE) return 0; /* Teardown belongs to the handshake. */
    return DefWindowProcW(window, message, wparam, lparam);
}

/* Pump the owner thread while foreign-process DXGI calls use its HWND. */
static DWORD wait_with_messages(HANDLE event, HANDLE child, DWORD timeout) {
    HANDLE waits[2] = {event, child};
    DWORD count = event == child ? 1u : 2u;
    ULONGLONG started = GetTickCount64();
    MSG message;
    for (;;) {
        ULONGLONG elapsed = GetTickCount64() - started;
        DWORD remaining, result, pumped = 0;
        if (elapsed >= timeout) return WAIT_TIMEOUT;
        remaining = timeout - (DWORD)elapsed;
        result = MsgWaitForMultipleObjects(count, waits, FALSE, remaining, QS_ALLINPUT);
        if (result != WAIT_OBJECT_0 + count) return result;
        while (pumped++ < 64u && PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
            if (message.message == WM_QUIT) return WAIT_FAILED;
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
    }
}

static DWORD WINAPI watchdog(void *parameter) {
    struct watchdog_context *context = (struct watchdog_context *)parameter;
    DWORD result = WaitForSingleObject(context->finished, HARD_TIMEOUT_MS);
    if (result == WAIT_OBJECT_0) return 0;
    marker("hard_deadline", "FAIL", result);
    TerminateJobObject(context->job, 198u);
    result = WaitForSingleObject(context->child, CLEANUP_TIMEOUT_MS);
    marker("child_cleanup", result == WAIT_OBJECT_0 ? "VERIFIED_TERMINATED" : "FAIL",
           result);
    /* The job handle is closed by process exit even if a driver call is stuck. */
    ExitProcess(198u);
    return 198u;
}

static DWORD present_frames(struct shared_block *block, HWND window,
                             ID3D11Device *device, ID3D11DeviceContext *context,
                             IDXGISwapChain *swapchain, HANDLE stop,
                             HANDLE parent, int resized) {
    ID3D11Texture2D *buffer = NULL;
    ID3D11RenderTargetView *view = NULL;
    D3D11_TEXTURE2D_DESC desc;
    const float initial_color[4] = {0.08f, 0.35f, 0.85f, 1.0f};
    const float resized_color[4] = {0.90f, 0.25f, 0.08f, 1.0f};
    HRESULT hr;
    DWORD frame, result = 0, owner = 0;

    GetWindowThreadProcessId(window, &owner);
    if (!IsWindow(window) || owner != block->parent_pid || owner == GetCurrentProcessId()) {
        block->detail = ERROR_INVALID_WINDOW_HANDLE;
        return 61u;
    }
    hr = IDXGISwapChain_GetBuffer(swapchain, 0, &IID_ID3D11Texture2D, (void **)&buffer);
    if (FAILED(hr)) { block->detail = (DWORD)hr; return 62u; }
    ID3D11Texture2D_GetDesc(buffer, &desc);
    if (desc.Width != block->width || desc.Height != block->height ||
        desc.Format != DXGI_FORMAT_R8G8B8A8_UNORM || desc.SampleDesc.Count != 1u) {
        block->detail = desc.Format;
        result = 63u;
        goto cleanup;
    }
    hr = ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)buffer, NULL, &view);
    if (FAILED(hr)) { block->detail = (DWORD)hr; result = 64u; goto cleanup; }
    for (frame = 0; frame < FRAME_COUNT; ++frame) {
        if (WaitForSingleObject(stop, 0) != WAIT_TIMEOUT ||
            WaitForSingleObject(parent, 0) != WAIT_TIMEOUT) {
            block->detail = ERROR_CANCELLED;
            result = 65u;
            break;
        }
        ID3D11DeviceContext_ClearRenderTargetView(context, view,
                                                  resized ? resized_color : initial_color);
        hr = IDXGISwapChain_Present(swapchain, 0, 0);
        block->present_hr = hr;
        /* Occlusion and other success-status codes are not a successful present. */
        if (hr != S_OK) { block->detail = (DWORD)hr; result = 66u; break; }
        if (resized) ++block->resized_frames;
        else ++block->initial_frames;
        Sleep(16u);
    }
cleanup:
    ID3D11DeviceContext_ClearState(context);
    ID3D11DeviceContext_Flush(context);
    if (view != NULL) ID3D11RenderTargetView_Release(view);
    if (buffer != NULL) ID3D11Texture2D_Release(buffer);
    return result;
}

static DWORD run_child(DWORD parent_pid, ULONGLONG nonce) {
    char name[128];
    HANDLE mapping = NULL, command_event = NULL, result_event = NULL;
    HANDLE stop = NULL, parent = NULL, waits[3];
    struct shared_block *block = NULL;
    HMODULE library = NULL;
    create_device_fn create = NULL;
    ID3D11Device *device = NULL;
    ID3D11DeviceContext *context = NULL;
    IDXGIDevice *dxgi_device = NULL;
    IDXGIAdapter *adapter = NULL;
    IDXGIFactory *factory = NULL;
    IDXGISwapChain *swapchain = NULL;
    D3D_FEATURE_LEVEL requested = D3D_FEATURE_LEVEL_11_0, obtained;
    DXGI_SWAP_CHAIN_DESC desc;
    HWND window = NULL;
    DWORD result = 20u, wait_result, owner = 0, expected = COMMAND_INITIAL;
    HRESULT hr;

    if (!object_name(name, "Map", parent_pid, nonce)) goto cleanup;
    mapping = OpenFileMappingA(FILE_MAP_ALL_ACCESS, FALSE, name);
    if (mapping == NULL) goto cleanup;
    block = (struct shared_block *)MapViewOfFile(mapping, FILE_MAP_ALL_ACCESS,
                                                 0, 0, sizeof(*block));
    if (block == NULL) goto cleanup;
    if (!object_name(name, "Command", parent_pid, nonce)) goto cleanup;
    command_event = OpenEventA(SYNCHRONIZE, FALSE, name);
    if (!object_name(name, "Result", parent_pid, nonce)) goto cleanup;
    result_event = OpenEventA(EVENT_MODIFY_STATE, FALSE, name);
    if (!object_name(name, "Stop", parent_pid, nonce)) goto cleanup;
    stop = OpenEventA(SYNCHRONIZE, FALSE, name);
    parent = OpenProcess(SYNCHRONIZE, FALSE, parent_pid);
    if (command_event == NULL || result_event == NULL || stop == NULL || parent == NULL)
        goto cleanup;
    if (block->magic != IPC_MAGIC || block->version != IPC_VERSION ||
        block->parent_pid != parent_pid || block->nonce != nonce ||
        block->child_pid != GetCurrentProcessId() || block->child_pid == parent_pid) {
        block->detail = ERROR_INVALID_DATA;
        result = 21u;
        goto report_failure;
    }
    window = (HWND)(ULONG_PTR)block->window_value;
    GetWindowThreadProcessId(window, &owner);
    if (!IsWindow(window) || owner != parent_pid || owner == block->child_pid) {
        block->detail = ERROR_INVALID_WINDOW_HANDLE;
        result = 22u;
        goto report_failure;
    }
    marker("foreign_hwnd", "VERIFIED", owner);
    waits[0] = command_event; waits[1] = stop; waits[2] = parent;
    for (;;) {
        wait_result = WaitForMultipleObjects(3u, waits, FALSE, STAGE_TIMEOUT_MS);
        if (wait_result != WAIT_OBJECT_0) {
            block->detail = wait_result == WAIT_FAILED ? GetLastError() : wait_result;
            result = 23u;
            goto report_failure;
        }
        if ((DWORD)block->command != expected) {
            block->detail = (DWORD)block->command;
            result = 24u;
            goto report_failure;
        }
        if (expected == COMMAND_INITIAL) {
            library = LoadLibraryW(L"d3d11.dll");
            if (library == NULL) {
                block->detail = GetLastError(); result = 60u; goto report_failure;
            }
            create = (create_device_fn)GetProcAddress(library, "D3D11CreateDevice");
            if (create == NULL) {
                block->detail = GetLastError(); result = 60u; goto report_failure;
            }
            hr = create(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, &requested, 1u,
                        D3D11_SDK_VERSION, &device, &obtained, &context);
            marker("create_device", FAILED(hr) ? "REJECTED" : "ACCEPTED", (DWORD)hr);
            if (FAILED(hr) || obtained < requested) {
                block->detail = FAILED(hr) ? (DWORD)hr : (DWORD)obtained;
                result = 60u; goto report_failure;
            }
            hr = ID3D11Device_QueryInterface(device, &IID_IDXGIDevice, (void **)&dxgi_device);
            if (FAILED(hr)) { block->detail = (DWORD)hr; result = 67u; goto report_failure; }
            hr = IDXGIDevice_GetAdapter(dxgi_device, &adapter);
            if (FAILED(hr)) { block->detail = (DWORD)hr; result = 67u; goto report_failure; }
            hr = IDXGIAdapter_GetParent(adapter, &IID_IDXGIFactory, (void **)&factory);
            if (FAILED(hr)) { block->detail = (DWORD)hr; result = 67u; goto report_failure; }
            zero_bytes(&desc, sizeof(desc));
            desc.BufferDesc.Width = block->width;
            desc.BufferDesc.Height = block->height;
            desc.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
            desc.SampleDesc.Count = 1u;
            desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
            desc.BufferCount = 2u;
            desc.OutputWindow = window;
            desc.Windowed = TRUE;
            desc.SwapEffect = DXGI_SWAP_EFFECT_DISCARD;
            hr = IDXGIFactory_CreateSwapChain(factory, (IUnknown *)device, &desc, &swapchain);
            block->create_swapchain_hr = hr;
            marker("create_swapchain_foreign_hwnd", FAILED(hr) ? "REJECTED" : "ACCEPTED",
                   (DWORD)hr);
            if (FAILED(hr)) { block->detail = (DWORD)hr; result = 68u; goto report_failure; }
            result = present_frames(block, window, device, context, swapchain, stop, parent, 0);
            if (result != 0) goto report_failure;
        } else if (expected == COMMAND_RESIZE) {
            hr = IDXGISwapChain_ResizeBuffers(swapchain, 2u, block->width, block->height,
                                               DXGI_FORMAT_R8G8B8A8_UNORM, 0);
            block->resize_hr = hr;
            marker("resize_buffers", FAILED(hr) ? "REJECTED" : "ACCEPTED", (DWORD)hr);
            if (FAILED(hr)) { block->detail = (DWORD)hr; result = 69u; goto report_failure; }
            result = present_frames(block, window, device, context, swapchain, stop, parent, 1);
            if (result != 0) goto report_failure;
        } else if (expected == COMMAND_RELEASE) {
            ID3D11DeviceContext_ClearState(context);
            ID3D11DeviceContext_Flush(context);
            IDXGISwapChain_Release(swapchain); swapchain = NULL;
            IDXGIFactory_Release(factory); factory = NULL;
            IDXGIAdapter_Release(adapter); adapter = NULL;
            IDXGIDevice_Release(dxgi_device); dxgi_device = NULL;
            ID3D11DeviceContext_Release(context); context = NULL;
            ID3D11Device_Release(device); device = NULL;
            FreeLibrary(library); library = NULL;
            block->resources_released = 1u;
        } else {
            if (IsWindow(window) || block->window_value != 0) {
                block->detail = ERROR_INVALID_DATA; result = 70u; goto report_failure;
            }
            block->destroy_observed = 1u;
        }
        InterlockedExchange(&block->completed_command, (LONG)expected);
        if (!SetEvent(result_event)) {
            block->detail = GetLastError(); result = 25u; goto report_failure;
        }
        if (expected == COMMAND_DESTROYED) { result = 0; break; }
        ++expected;
    }
    goto cleanup;
report_failure:
    block->failure_code = result;
    InterlockedExchange(&block->completed_command, (LONG)expected);
    if (result_event != NULL) SetEvent(result_event);
cleanup:
    marker("child_exit", result == 0 ? "API_CHECKS_COMPLETE" : "FAIL", result);
    if (context != NULL) ID3D11DeviceContext_ClearState(context);
    if (swapchain != NULL) IDXGISwapChain_Release(swapchain);
    if (factory != NULL) IDXGIFactory_Release(factory);
    if (adapter != NULL) IDXGIAdapter_Release(adapter);
    if (dxgi_device != NULL) IDXGIDevice_Release(dxgi_device);
    if (context != NULL) ID3D11DeviceContext_Release(context);
    if (device != NULL) ID3D11Device_Release(device);
    if (library != NULL) FreeLibrary(library);
    if (parent != NULL) CloseHandle(parent);
    if (stop != NULL) CloseHandle(stop);
    if (result_event != NULL) CloseHandle(result_event);
    if (command_event != NULL) CloseHandle(command_event);
    if (block != NULL) UnmapViewOfFile(block);
    if (mapping != NULL) CloseHandle(mapping);
    return result;
}

static DWORD issue_command(struct shared_block *block, HANDLE command_event,
                            HANDLE result_event, HANDLE child, LONG command) {
    DWORD waited;
    InterlockedExchange(&block->command, command);
    if (!SetEvent(command_event)) {
        block->detail = GetLastError();
        return 50u;
    }
    waited = wait_with_messages(result_event, child, STAGE_TIMEOUT_MS);
    if (waited != WAIT_OBJECT_0) {
        block->detail = waited == WAIT_FAILED ? GetLastError() : waited;
        return 51u;
    }
    if (block->failure_code != 0) return block->failure_code;
    if (block->completed_command != command) {
        block->detail = (DWORD)block->completed_command;
        return 52u;
    }
    return 0;
}

static DWORD run_parent(BOOL child_window) {
    static WCHAR executable[32768], command_line[32768];
    static struct watchdog_context watchdog_data;
    const WCHAR *class_name = L"GameBridgeCrossProcessGraphics";
    HINSTANCE instance = GetModuleHandleW(NULL);
    WNDCLASSW window_class;
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION job_limits;
    STARTUPINFOW startup;
    PROCESS_INFORMATION process;
    RECT rectangle;
    HWND window = NULL, root = NULL;
    HANDLE mapping = NULL, command_event = NULL, result_event = NULL, stop = NULL;
    HANDLE job = NULL, deadline_finished = NULL, watchdog_thread = NULL;
    struct shared_block *block = NULL;
    char name[128];
    DWORD parent_pid = GetCurrentProcessId(), object_error, length, result = 20u;
    DWORD detail = 0, child_exit = STILL_ACTIVE, wait_result;
    int class_registered = 0, forced_termination = 0, cleanup_verified = 0;
    LARGE_INTEGER counter;
    ULONGLONG nonce;

    marker("fixture_begin", "ACCOUNT_FREE", parent_pid);
    zero_bytes(&process, sizeof(process));
    counter.QuadPart = 0;
    QueryPerformanceCounter(&counter);
    nonce = (ULONGLONG)counter.QuadPart ^ (GetTickCount64() << 19) ^
            ((ULONGLONG)parent_pid << 37) ^ 0xa0761d6478bd642fULL;
    if (nonce == 0) nonce = 1;
    if (!object_name(name, "Map", parent_pid, nonce)) goto cleanup;
    mapping = CreateFileMappingA(INVALID_HANDLE_VALUE, NULL, PAGE_READWRITE,
                                 0, sizeof(*block), name);
    object_error = GetLastError();
    if (mapping == NULL || object_error == ERROR_ALREADY_EXISTS) {
        detail = object_error; goto cleanup;
    }
    block = (struct shared_block *)MapViewOfFile(mapping, FILE_MAP_ALL_ACCESS,
                                                 0, 0, sizeof(*block));
    if (block == NULL) { detail = GetLastError(); goto cleanup; }
    zero_bytes(block, sizeof(*block));
    block->magic = IPC_MAGIC; block->version = IPC_VERSION;
    block->parent_pid = parent_pid; block->nonce = nonce;
    block->width = INITIAL_WIDTH; block->height = INITIAL_HEIGHT;
    block->create_swapchain_hr = E_PENDING;
    block->present_hr = E_PENDING; block->resize_hr = E_PENDING;
    if (!object_name(name, "Command", parent_pid, nonce)) goto cleanup;
    command_event = CreateEventA(NULL, FALSE, FALSE, name);
    object_error = GetLastError();
    if (command_event == NULL || object_error == ERROR_ALREADY_EXISTS) {
        detail = object_error; goto cleanup;
    }
    if (!object_name(name, "Result", parent_pid, nonce)) goto cleanup;
    result_event = CreateEventA(NULL, FALSE, FALSE, name);
    object_error = GetLastError();
    if (result_event == NULL || object_error == ERROR_ALREADY_EXISTS) {
        detail = object_error; goto cleanup;
    }
    if (!object_name(name, "Stop", parent_pid, nonce)) goto cleanup;
    stop = CreateEventA(NULL, TRUE, FALSE, name);
    object_error = GetLastError();
    if (stop == NULL || object_error == ERROR_ALREADY_EXISTS) {
        detail = object_error;
        if (stop != NULL) { CloseHandle(stop); stop = NULL; }
        goto cleanup;
    }
    result = 30u;
    zero_bytes(&window_class, sizeof(window_class));
    window_class.style = CS_OWNDC;
    window_class.lpfnWndProc = window_proc;
    window_class.hInstance = instance;
    window_class.hCursor = LoadCursorW(NULL, MAKEINTRESOURCEW(32512u));
    window_class.lpszClassName = class_name;
    if (!RegisterClassW(&window_class)) { detail = GetLastError(); goto cleanup; }
    class_registered = 1;
    rectangle.left = 0; rectangle.top = 0;
    rectangle.right = child_window ? RESIZED_WIDTH + 64 : INITIAL_WIDTH;
    rectangle.bottom = child_window ? RESIZED_HEIGHT + 64 : INITIAL_HEIGHT;
    if (!AdjustWindowRect(&rectangle, WS_OVERLAPPEDWINDOW, FALSE)) {
        detail = GetLastError(); goto cleanup;
    }
    window = CreateWindowExW(0, class_name,
                             L"GameBridge foreign-HWND API diagnostic (display unverified)",
                             WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                             CW_USEDEFAULT, CW_USEDEFAULT,
                             rectangle.right - rectangle.left, rectangle.bottom - rectangle.top,
                             NULL, NULL, instance, NULL);
    if (window == NULL) { detail = GetLastError(); goto cleanup; }
    if (child_window) {
        root = window;
        window = CreateWindowExW(0, class_name, L"", WS_CHILD | WS_VISIBLE,
                                 24, 32, INITIAL_WIDTH, INITIAL_HEIGHT, root, NULL, instance, NULL);
        if (window == NULL) { detail = GetLastError(); goto cleanup; }
        marker("foreign_child_hwnd", "OWNED", parent_pid);
    }
    block->window_value = (ULONGLONG)(ULONG_PTR)window;
    ShowWindow(window, SW_SHOW);
    UpdateWindow(window);
    result = 40u;
    job = CreateJobObjectW(NULL, NULL);
    if (job == NULL) { detail = GetLastError(); goto cleanup; }
    zero_bytes(&job_limits, sizeof(job_limits));
    job_limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation,
                                 &job_limits, sizeof(job_limits))) {
        detail = GetLastError(); goto cleanup;
    }
    length = GetModuleFileNameW(NULL, executable, 32768u);
    if (length == 0 || length >= 32767u ||
        !child_command(command_line, 32768u, executable, parent_pid, nonce)) {
        detail = ERROR_INVALID_NAME; goto cleanup;
    }
    zero_bytes(&startup, sizeof(startup)); startup.cb = sizeof(startup);
    if (!CreateProcessW(executable, command_line, NULL, NULL, FALSE, CREATE_SUSPENDED,
                         NULL, NULL, &startup, &process)) {
        detail = GetLastError(); goto cleanup;
    }
    block->child_pid = process.dwProcessId;
    if (process.dwProcessId == parent_pid || !AssignProcessToJobObject(job, process.hProcess)) {
        detail = GetLastError(); goto cleanup;
    }
    deadline_finished = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (deadline_finished == NULL) { detail = GetLastError(); goto cleanup; }
    watchdog_data.finished = deadline_finished;
    watchdog_data.job = job; watchdog_data.child = process.hProcess;
    watchdog_thread = CreateThread(NULL, 0, watchdog, &watchdog_data, 0, NULL);
    if (watchdog_thread == NULL) { detail = GetLastError(); goto cleanup; }
    if (ResumeThread(process.hThread) == (DWORD)-1) { detail = GetLastError(); goto cleanup; }
    marker("child_started", "OWNED", process.dwProcessId);
    result = issue_command(block, command_event, result_event, process.hProcess, COMMAND_INITIAL);
    if (result != 0) {
        if (block->create_swapchain_hr != E_PENDING)
            marker("create_swapchain_foreign_hwnd",
                   FAILED(block->create_swapchain_hr) ? "REJECTED" : "ACCEPTED",
                   (DWORD)block->create_swapchain_hr);
        if (block->present_hr != E_PENDING)
            marker("present_initial", block->present_hr == S_OK ? "S_OK" : "NOT_S_OK",
                   (DWORD)block->present_hr);
        goto cleanup;
    }
    marker("create_swapchain_foreign_hwnd", "ACCEPTED", (DWORD)block->create_swapchain_hr);
    marker("present_initial", "S_OK", (DWORD)block->present_hr);
    marker("initial_clear_present", "API_ACCEPTED", block->initial_frames);
    if (block->create_swapchain_hr != S_OK || block->present_hr != S_OK ||
        block->initial_frames != FRAME_COUNT) { result = 53u; goto cleanup; }
    rectangle.left = 0; rectangle.top = 0;
    rectangle.right = RESIZED_WIDTH; rectangle.bottom = RESIZED_HEIGHT;
    result = 31u;
    if ((!child_window && !AdjustWindowRect(&rectangle, WS_OVERLAPPEDWINDOW, FALSE)) ||
        !SetWindowPos(window, NULL, 32, 24, rectangle.right - rectangle.left, rectangle.bottom - rectangle.top,
                       (child_window ? 0 : SWP_NOMOVE) | SWP_NOZORDER | SWP_NOACTIVATE)) {
        detail = GetLastError(); goto cleanup;
    }
    block->width = RESIZED_WIDTH; block->height = RESIZED_HEIGHT;
    block->present_hr = E_PENDING;
    result = issue_command(block, command_event, result_event, process.hProcess, COMMAND_RESIZE);
    if (result != 0) {
        if (block->resize_hr != E_PENDING)
            marker("resize_buffers", FAILED(block->resize_hr) ? "REJECTED" : "ACCEPTED",
                   (DWORD)block->resize_hr);
        if (block->present_hr != E_PENDING)
            marker("present_resized", block->present_hr == S_OK ? "S_OK" : "NOT_S_OK",
                   (DWORD)block->present_hr);
        goto cleanup;
    }
    marker("resize_buffers", "ACCEPTED", (DWORD)block->resize_hr);
    marker("present_resized", "S_OK", (DWORD)block->present_hr);
    marker("resize_clear_present", "API_ACCEPTED", block->resized_frames);
    if (block->resize_hr != S_OK || block->present_hr != S_OK ||
        block->resized_frames != FRAME_COUNT) { result = 54u; goto cleanup; }
    result = issue_command(block, command_event, result_event, process.hProcess, COMMAND_RELEASE);
    if (result != 0) goto cleanup;
    if (block->resources_released != 1u) { result = 55u; goto cleanup; }
    marker("release_before_destroy", "VERIFIED", block->resources_released);
    result = 32u;
    if (!DestroyWindow(window) || IsWindow(window)) { detail = GetLastError(); goto cleanup; }
    window = NULL; block->window_value = 0;
    result = issue_command(block, command_event, result_event, process.hProcess, COMMAND_DESTROYED);
    if (result != 0) goto cleanup;
    if (block->destroy_observed != 1u) { result = 56u; goto cleanup; }
    marker("destroy_handshake", "VERIFIED", block->destroy_observed);
cleanup:
    if (result != 0 && block != NULL && block->detail != 0) detail = block->detail;
    if (result != 0) marker("fixture_api_checks", "FAIL", result);
    if (stop != NULL && !SetEvent(stop)) {
        marker("stop_event", "FAIL", GetLastError());
        if (result == 0) result = 80u;
    }
    if (process.hProcess != NULL) {
        /* Every created child is reaped, including a still-suspended start failure. */
        wait_result = wait_with_messages(process.hProcess, process.hProcess, CLEANUP_TIMEOUT_MS);
        if (wait_result != WAIT_OBJECT_0) {
            forced_termination = 1;
            if (!TerminateProcess(process.hProcess, 199u) &&
                WaitForSingleObject(process.hProcess, 0) != WAIT_OBJECT_0) {
                marker("terminate_owned_child", "FAIL", GetLastError());
            }
            wait_result = WaitForSingleObject(process.hProcess, CLEANUP_TIMEOUT_MS);
        }
        if (wait_result == WAIT_OBJECT_0 && GetExitCodeProcess(process.hProcess, &child_exit) &&
            child_exit != STILL_ACTIVE) cleanup_verified = 1;
        marker("child_cleanup", cleanup_verified ? "VERIFIED" : "FAIL", child_exit);
        if (!cleanup_verified || forced_termination || child_exit != 0) {
            if (result == 0) result = 81u;
        }
    }
    /* Keep the watchdog and job alive through potentially blocking window teardown. */
    if (window != NULL && IsWindow(window) && !DestroyWindow(window)) {
        marker("window_cleanup", "FAIL", GetLastError());
        if (result == 0) result = 82u;
    }
    if (root != NULL && IsWindow(root) && !DestroyWindow(root)) {
        marker("root_cleanup", "FAIL", GetLastError());
        if (result == 0) result = 82u;
    }
    if (class_registered && !UnregisterClassW(class_name, instance)) {
        marker("window_class_cleanup", "FAIL", GetLastError());
        if (result == 0) result = 83u;
    }
    if (watchdog_thread != NULL) {
        if (!SetEvent(deadline_finished) ||
            WaitForSingleObject(watchdog_thread, CLEANUP_TIMEOUT_MS) != WAIT_OBJECT_0) {
            marker("watchdog_cleanup", "FAIL", GetLastError());
            ExitProcess(84u);
        }
        CloseHandle(watchdog_thread);
    }
    if (deadline_finished != NULL) CloseHandle(deadline_finished);
    if (process.hThread != NULL) CloseHandle(process.hThread);
    if (process.hProcess != NULL) CloseHandle(process.hProcess);
    if (job != NULL) CloseHandle(job);
    if (stop != NULL) CloseHandle(stop);
    if (result_event != NULL) CloseHandle(result_event);
    if (command_event != NULL) CloseHandle(command_event);
    if (block != NULL) UnmapViewOfFile(block);
    if (mapping != NULL) CloseHandle(mapping);
    marker("fixture_detail", result == 0 ? "API_CHECKS_COMPLETE" : "FAIL", detail);
    if (result == 0 && cleanup_verified) {
        write_text("GAMEBRIDGE_CROSS_PROCESS_RESULT api_checks=PASS foreign_hwnd=1 "
                   "create_swapchain=1 clear_present=1 resize=1 release_destroy=1 "
                   "child_cleanup=1 displayed_pixels=UNVERIFIED runtime_provider=UNVERIFIED\n");
    } else {
        write_text("GAMEBRIDGE_CROSS_PROCESS_RESULT api_checks=FAIL "
                   "displayed_pixels=UNVERIFIED runtime_provider=UNVERIFIED\n");
    }
    return result;
}

void entry(void) {
    const WCHAR *cursor = GetCommandLineW();
    static WCHAR executable[32768];
    WCHAR mode[32], parent_text[16], nonce_text[32], extra[4];
    ULONGLONG parent_pid, nonce;
    int parsed = next_arg(&cursor, executable, 32768u);
    if (parsed == 1) {
        parsed = next_arg(&cursor, mode, 32u);
        if (parsed == 0) ExitProcess(run_parent(FALSE));
        if (parsed == 1 && wide_equal(mode, L"--child-window") && next_arg(&cursor, extra, 4u) == 0)
            ExitProcess(run_parent(TRUE));
        if (parsed == 1 && wide_equal(mode, L"--child") &&
            next_arg(&cursor, parent_text, 16u) == 1 &&
            next_arg(&cursor, nonce_text, 32u) == 1 &&
            next_arg(&cursor, extra, 4u) == 0 &&
            parse_hex(parent_text, 8u, &parent_pid) && parent_pid != 0 &&
            parse_hex(nonce_text, 16u, &nonce) && nonce != 0)
            ExitProcess(run_child((DWORD)parent_pid, nonce));
    }
    marker("arguments", "FAIL", ERROR_INVALID_PARAMETER);
    ExitProcess(10u);
}
