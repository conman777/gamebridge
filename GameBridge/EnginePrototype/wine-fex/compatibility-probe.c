/* Account-free fixtures built separately so one missing runtime cannot hide another result. */
#define WIN32_LEAN_AND_MEAN
#define COBJMACROS
#include <windows.h>
#include <stdio.h>
#include <stdint.h>
#include <string.h>

#define REQUIRE(expr) do { if (!(expr)) { fprintf(stderr, "FAIL %s line=%d\n", #expr, __LINE__); return 1; } } while (0)

#if defined(GB_METAL_MODULES)
/* Check the Windows loader boundary even when the host has no GPU. A DLL
 * export proves neither device creation nor a rendered frame. */
static int loads(const WCHAR *dll, const char *name) {
    HMODULE module = LoadLibraryW(dll);
    FARPROC symbol = module ? GetProcAddress(module, name) : NULL;
    if (!symbol) {
        fprintf(stderr, "FAIL load %ls!%s error=%lu\n", dll, name, GetLastError());
        return 0;
    }
    printf("LOADED %ls!%s\n", dll, name);
    fflush(stdout);
    /* Balance this reference. Re-opening DXGI below also exercises Wine's
     * image and thread-helper lifetime where the DLL can be unloaded. */
    return FreeLibrary(module) != 0;
}

int main(void) {
    REQUIRE(loads(L"winemetal.dll", "CreateMetalViewFromHWND"));
    for (int round = 0; round < 2; ++round)
        REQUIRE(loads(L"dxgi.dll", "CreateDXGIFactory1"));
    REQUIRE(loads(L"d3d11.dll", "D3D11CreateDevice"));
    REQUIRE(loads(L"d3d10core.dll", "D3D10CoreCreateDevice"));
#ifdef _WIN64
    REQUIRE(loads(L"d3d12.dll", "D3D12CreateDevice"));
    HMODULE core = LoadLibraryW(L"d3d12core.dll");
    REQUIRE(core && FreeLibrary(core));
    puts("PASS metal modules 64");
#else
    puts("PASS metal modules 32");
#endif
    return 0;
}
#elif defined(GB_VECTORS)
/* Compile the entry point for baseline x64. A Windows program may be
 * translated by FEX or Rosetta, so test the guest, never the host CPU.
 * An unavailable instruction must not prevent the other probes running. */
#include <immintrin.h>
#include <intrin.h>
#ifndef PF_XSAVE_ENABLED
#define PF_XSAVE_ENABLED 17
#endif
#ifndef PF_AVX_INSTRUCTIONS_AVAILABLE
#define PF_AVX_INSTRUCTIONS_AVAILABLE 39
#endif
#ifndef PF_AVX2_INSTRUCTIONS_AVAILABLE
#define PF_AVX2_INSTRUCTIONS_AVAILABLE 40
#endif

__attribute__((noinline, target("xsave")))
static int ymm_enabled(void) {
    return (_xgetbv(0) & 6) == 6;
}

__attribute__((noinline, target("avx")))
static void vector_add(const float *in, float *out) {
    __m256 value = _mm256_loadu_ps(in);
    _mm256_storeu_ps(out, _mm256_add_ps(value, value));
}

__attribute__((noinline, target("avx2")))
static void exchange_halves(const int *in, int *out) {
    __m256i value = _mm256_loadu_si256((const __m256i *)in);
    __m256i swapped = _mm256_permute2x128_si256(value, value, 1);
    _mm256_storeu_si256((__m256i *)out, _mm256_add_epi32(swapped, _mm256_set1_epi32(7)));
}

int main(int argc, char **argv) {
    int cpu[4];
    __cpuidex(cpu, 0, 0);
    int max_leaf = cpu[0];
    unsigned flags = 0, extended = 0;
    if (max_leaf >= 1) {
        __cpuidex(cpu, 1, 0);
        flags = cpu[2];
    }
    if (max_leaf >= 7) {
        __cpuidex(cpu, 7, 0);
        extended = cpu[1];
    }
    const unsigned xsave = (1u << 26) | (1u << 27);
    int cpu_avx = !!(flags & (1u << 28));
    int cpu_avx2 = !!(extended & (1u << 5));
    int win_avx2 = !!IsProcessorFeaturePresent(PF_AVX2_INSTRUCTIONS_AVAILABLE);
    /* On macOS 15 Rosetta can translate AVX2 without exposing XSAVE.
     * Only the launcher selects this case, for this isolated process.
     * Require both feature bits, both Windows flags and the observed
     * Rosetta signature. Never execute XGETBV without XSAVE and OSXSAVE. */
    int translated = argc == 2 && !strcmp(argv[1], "--rosetta-15") &&
        max_leaf == 7 && !(flags & xsave) && cpu_avx && cpu_avx2 &&
        !IsProcessorFeaturePresent(PF_XSAVE_ENABLED) &&
        IsProcessorFeaturePresent(PF_AVX_INSTRUCTIONS_AVAILABLE) && win_avx2;
    int avx = translated || (cpu_avx && (flags & xsave) == xsave && ymm_enabled());
    int avx2 = avx && cpu_avx2;
    int seed = GetTickCount() & 0xffff;
    if (avx) {
        float in[8], out[8];
        for (int i = 0; i < 8; ++i) in[i] = (float)(seed - 13 * i);
        vector_add(in, out);
        for (int i = 0; i < 8; ++i) REQUIRE(out[i] == (float)(2 * (seed - 13 * i)));
    }
    if (avx2) {
        int in[8], out[8];
        for (int i = 0; i < 8; ++i) in[i] = seed + 31 * i;
        exchange_halves(in, out);
        for (int i = 0; i < 8; ++i) REQUIRE(out[i] == seed + 31 * (i ^ 4) + 7);
    }
    printf("VECTORS bits=64 avx=%d avx2=%d win_avx2=%d%s\n", avx, avx2, win_avx2,
           translated ? " xsave=0" : "");
    puts("PASS vectors");
    return 0;
}

#elif defined(GB_PLATFORM)
#include <mmsystem.h>
#include <xinput.h>

static DWORD WINAPI worker(void *context) {
    for (DWORD i = 0; i < 32768; ++i) InterlockedIncrement((volatile LONG *)context);
    return 0;
}

int main(void) {
    SYSTEM_INFO info;
    GetSystemInfo(&info);
    SIZE_T count = info.dwPageSize * 3;
    BYTE *mem = VirtualAlloc(NULL, count, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
    REQUIRE(mem);
    memset(mem, 0x59, count);
    DWORD old;
    REQUIRE(VirtualProtect(mem + info.dwPageSize, info.dwPageSize, PAGE_READONLY, &old));
    MEMORY_BASIC_INFORMATION mapping;
    REQUIRE(VirtualQuery(mem + info.dwPageSize, &mapping, sizeof(mapping)) == sizeof(mapping));
    REQUIRE(mapping.Protect == PAGE_READONLY);
    mem[0] = 1;
    mem[2 * info.dwPageSize] = 2;
    REQUIRE(mem[info.dwPageSize] == 0x59);
    REQUIRE(VirtualFree(mem, 0, MEM_RELEASE));

    HANDLE threads[4];
    volatile LONG total = 0;
    LARGE_INTEGER start, end, frequency;
    REQUIRE(QueryPerformanceFrequency(&frequency) && QueryPerformanceCounter(&start));
    for (int i = 0; i < 4; ++i) {
        threads[i] = CreateThread(NULL, 0, worker, (void *)&total, 0, NULL);
        REQUIRE(threads[i]);
    }
    REQUIRE(WaitForMultipleObjects(4, threads, TRUE, 10000) == WAIT_OBJECT_0);
    for (int i = 0; i < 4; ++i) CloseHandle(threads[i]);
    REQUIRE(QueryPerformanceCounter(&end) && total == 131072);
    WAVEFORMATEX pcm = { WAVE_FORMAT_PCM, 2, 48000, 192000, 4, 16, 0 };
    MMRESULT audio = waveOutOpen(NULL, WAVE_MAPPER, &pcm, 0, 0, WAVE_FORMAT_QUERY);
    HMODULE input = LoadLibraryW(L"xinput1_4.dll");
    typedef DWORD (WINAPI *read_pad)(DWORD, XINPUT_STATE *);
    read_pad get_state = input ? (read_pad)GetProcAddress(input, "XInputGetState") : NULL;
    XINPUT_STATE pad;
    DWORD controller = get_state ? get_state(0, &pad) : ERROR_PROC_NOT_FOUND;
    printf("PLATFORM bits=%u page=%lu atomic_ms=%.3f audio_query=%u controller_query=%lu\n",
        (unsigned)(sizeof(void *) * 8), info.dwPageSize, 1000.0 * (end.QuadPart - start.QuadPart) / frequency.QuadPart,
        (unsigned)audio, controller);
    /* No controller or audio device is a valid host configuration. */
    REQUIRE(get_state && (controller == ERROR_SUCCESS || controller == ERROR_DEVICE_NOT_CONNECTED));
    REQUIRE(audio == MMSYSERR_NOERROR || audio == MMSYSERR_NODRIVER || audio == MMSYSERR_BADDEVICEID);
    puts("PASS platform");
    return 0;
}

#elif defined(GB_VULKAN)
/* Minimal Vulkan 1.0 ABI. No dependency on the Vulkan SDK or a static import. */
typedef struct { uint32_t type; const void *next; uint32_t flags; const void *app;
    uint32_t layerCount; const char *const *layers; uint32_t extensionCount; const char *const *extensions; } InstanceInfo;
typedef int32_t (WINAPI *Create)(const InstanceInfo *, const void *, void **);
typedef int32_t (WINAPI *Enumerate)(void *, uint32_t *, void **);
typedef void (WINAPI *Destroy)(void *, const void *);
int main(void) {
    HMODULE vk = LoadLibraryW(L"vulkan-1.dll");
    REQUIRE(vk);
    Create create = (Create)GetProcAddress(vk, "vkCreateInstance");
    Enumerate enumerate = (Enumerate)GetProcAddress(vk, "vkEnumeratePhysicalDevices");
    Destroy destroy = (Destroy)GetProcAddress(vk, "vkDestroyInstance");
    REQUIRE(create && enumerate && destroy);
    InstanceInfo info = {.type = 1};
    void *instance = NULL;
    REQUIRE(create(&info, NULL, &instance) == 0);
    uint32_t count = 0;
    REQUIRE(enumerate(instance, &count, NULL) == 0 && count > 0);
    destroy(instance, NULL);
    printf("PASS vulkan bits=%u devices=%u\n", (unsigned)(8 * sizeof(void *)), count);
    return 0;
}

#elif defined(GB_DX8)
#include <d3d8.h>
int main(void) {
    IDirect3D8 *api = Direct3DCreate8(D3D_SDK_VERSION);
    REQUIRE(api && IDirect3D8_GetAdapterCount(api) > 0);
    D3DCAPS8 caps;
    REQUIRE(SUCCEEDED(IDirect3D8_GetDeviceCaps(api, 0, D3DDEVTYPE_HAL, &caps)));
    HWND window = CreateWindowA("STATIC", "GameBridge DX8", WS_OVERLAPPEDWINDOW,
        0, 0, 320, 240, NULL, NULL, GetModuleHandle(NULL), NULL);
    REQUIRE(window);
    D3DDISPLAYMODE mode;
    REQUIRE(SUCCEEDED(IDirect3D8_GetAdapterDisplayMode(api, D3DADAPTER_DEFAULT, &mode)));
    D3DPRESENT_PARAMETERS p = {0};
    p.Windowed = TRUE;
    p.SwapEffect = D3DSWAPEFFECT_DISCARD;
    p.hDeviceWindow = window;
    p.BackBufferFormat = mode.Format;
    IDirect3DDevice8 *device = NULL;
    REQUIRE(SUCCEEDED(IDirect3D8_CreateDevice(api, 0, D3DDEVTYPE_HAL, window,
        D3DCREATE_HARDWARE_VERTEXPROCESSING, &p, &device)));
    IDirect3DSurface8 *target = NULL, *copy = NULL;
    REQUIRE(SUCCEEDED(IDirect3DDevice8_CreateRenderTarget(device, 64, 64, D3DFMT_A8R8G8B8,
        D3DMULTISAMPLE_NONE, FALSE, &target)));
    REQUIRE(SUCCEEDED(IDirect3DDevice8_CreateImageSurface(device, 64, 64, D3DFMT_A8R8G8B8, &copy)));
    REQUIRE(SUCCEEDED(IDirect3DDevice8_SetRenderTarget(device, target, NULL)));
    REQUIRE(SUCCEEDED(IDirect3DDevice8_Clear(device, 0, NULL, D3DCLEAR_TARGET, 0xff3377bb, 1.0f, 0)));
    REQUIRE(SUCCEEDED(IDirect3DDevice8_CopyRects(device, target, NULL, 0, copy, NULL)));
    D3DLOCKED_RECT rect;
    REQUIRE(SUCCEEDED(IDirect3DSurface8_LockRect(copy, &rect, NULL, D3DLOCK_READONLY)));
    for (int y = 0; y < 64; ++y)
        for (int x = 0; x < 64; ++x)
            REQUIRE(((DWORD *)((BYTE *)rect.pBits + rect.Pitch * y))[x] == 0xff3377bb);
    IDirect3DSurface8_UnlockRect(copy);
    IDirect3DSurface8_Release(copy);
    IDirect3DSurface8_Release(target);
    IDirect3DDevice8_Release(device);
    DestroyWindow(window);
    IDirect3D8_Release(api);
    printf("PASS dx8 readback bits=%u pixels=4096\n", (unsigned)(8 * sizeof(void *)));
    return 0;
}

#elif defined(GB_DX9)
#include <d3d9.h>
int main(void) {
    HWND window = CreateWindowA("STATIC", "GameBridge DX9", WS_OVERLAPPEDWINDOW,
        0, 0, 320, 240, NULL, NULL, GetModuleHandle(NULL), NULL);
    REQUIRE(window);
    IDirect3D9 *api = Direct3DCreate9(D3D_SDK_VERSION);
    REQUIRE(api);
    D3DPRESENT_PARAMETERS p = {0};
    p.Windowed = TRUE;
    p.SwapEffect = D3DSWAPEFFECT_DISCARD;
    p.hDeviceWindow = window;
    IDirect3DDevice9 *device = NULL;
    REQUIRE(SUCCEEDED(IDirect3D9_CreateDevice(api, 0, D3DDEVTYPE_HAL, window,
        D3DCREATE_HARDWARE_VERTEXPROCESSING, &p, &device)));
    IDirect3DSurface9 *target = NULL, *copy = NULL;
    REQUIRE(SUCCEEDED(IDirect3DDevice9_CreateRenderTarget(device, 64, 64, D3DFMT_A8R8G8B8,
        D3DMULTISAMPLE_NONE, 0, FALSE, &target, NULL)));
    REQUIRE(SUCCEEDED(IDirect3DDevice9_CreateOffscreenPlainSurface(device, 64, 64,
        D3DFMT_A8R8G8B8, D3DPOOL_SYSTEMMEM, &copy, NULL)));
    REQUIRE(SUCCEEDED(IDirect3DDevice9_ColorFill(device, target, NULL, 0xff3377bb)));
    REQUIRE(SUCCEEDED(IDirect3DDevice9_GetRenderTargetData(device, target, copy)));
    D3DLOCKED_RECT rect;
    REQUIRE(SUCCEEDED(IDirect3DSurface9_LockRect(copy, &rect, NULL, D3DLOCK_READONLY)));
    for (int y = 0; y < 64; ++y)
        for (int x = 0; x < 64; ++x)
            REQUIRE(((DWORD *)((BYTE *)rect.pBits + rect.Pitch * y))[x] == 0xff3377bb);
    IDirect3DSurface9_UnlockRect(copy);
    IDirect3DSurface9_Release(copy);
    IDirect3DSurface9_Release(target);
    IDirect3DDevice9_Release(device);
    IDirect3D9_Release(api);
    DestroyWindow(window);
    printf("PASS dx9 readback bits=%u pixels=4096\n", (unsigned)(8 * sizeof(void *)));
    return 0;
}

#elif defined(GB_DX10)
#include <d3d10.h>
int main(void) {
    ID3D10Device *device = NULL;
    REQUIRE(SUCCEEDED(D3D10CreateDevice(NULL, D3D10_DRIVER_TYPE_HARDWARE, NULL, 0, D3D10_SDK_VERSION, &device)));
    UINT support = 0;
    REQUIRE(SUCCEEDED(ID3D10Device_CheckFormatSupport(device, DXGI_FORMAT_R8G8B8A8_UNORM, &support)));
    REQUIRE(support & D3D10_FORMAT_SUPPORT_RENDER_TARGET);
    ID3D10Device_Release(device);
    puts("PASS dx10 device");
    return 0;
}
#else
#error Select one GameBridge fixture
#endif
