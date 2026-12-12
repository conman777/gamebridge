/* Tiny offscreen tests. Require a hardware device and compare every RGBA pixel
 * after a clear and GPU-to-CPU copy. No game, shaders, account or presentation.
 * Build separately for D3D11 and D3D12 so one API cannot hide another result. */
#define COBJMACROS
#define WIDL_C_INLINE_WRAPPERS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <initguid.h>
#include <stdint.h>
#include <stdio.h>

#define CHECK(expr) do { HRESULT hr = (expr); if (FAILED(hr)) { \
    fprintf(stderr, "CHECK_FAILED line=%d hr=0x%08lx\n", __LINE__, (unsigned long)hr); return 1; } } while (0)
enum { WIDTH = 17, HEIGHT = 9 };
static const float color[4] = { 1.0f, 0.0f, 1.0f, 1.0f };

static int pixels(const void *data, UINT pitch) {
    if (!data || pitch < WIDTH * 4) return 0;
    for (unsigned y = 0; y < HEIGHT; y++) {
        const BYTE *row = (const BYTE *)data + (size_t)y * pitch;
        for (unsigned x = 0; x < WIDTH; x++) {
            const BYTE *pixel = row + 4 * x;
            if (pixel[0] != 255 || pixel[1] != 0 || pixel[2] != 255 || pixel[3] != 255) return 0;
        }
    }
    return 1;
}

#if defined(GB_READBACK_11)
#include <d3d11.h>
int main(void) {
    ID3D11Device *device = NULL;
    ID3D11DeviceContext *context = NULL;
    D3D_FEATURE_LEVEL feature;
#ifdef GB_WARP_REFERENCE
    const D3D_DRIVER_TYPE driver = D3D_DRIVER_TYPE_WARP;
#else
    const D3D_DRIVER_TYPE driver = D3D_DRIVER_TYPE_HARDWARE;
#endif
    /* The implicit list starts at 11_0 even on a device with 11_1. Older
     * runtimes reject the 11_1 enumerator before trying the next entry. */
    const D3D_FEATURE_LEVEL levels[] = { D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0 };
    HRESULT created = D3D11CreateDevice(NULL, driver, NULL, 0, levels, ARRAYSIZE(levels),
                                       D3D11_SDK_VERSION, &device, &feature, &context);
    if (created == E_INVALIDARG) {
        created = D3D11CreateDevice(NULL, driver, NULL, 0, levels + 1, 1,
                                    D3D11_SDK_VERSION, &device, &feature, &context);
    }
    CHECK(created);
    D3D11_TEXTURE2D_DESC desc = {0};
    desc.Width = WIDTH; desc.Height = HEIGHT;
    desc.MipLevels = 1; desc.ArraySize = 1;
    desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM; desc.SampleDesc.Count = 1;
    desc.BindFlags = D3D11_BIND_RENDER_TARGET;
    ID3D11Texture2D *target = NULL, *staging = NULL;
    ID3D11RenderTargetView *view = NULL;
    CHECK(ID3D11Device_CreateTexture2D(device, &desc, NULL, &target));
    CHECK(ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)target, NULL, &view));
    desc.BindFlags = 0; desc.Usage = D3D11_USAGE_STAGING; desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    CHECK(ID3D11Device_CreateTexture2D(device, &desc, NULL, &staging));
    ID3D11DeviceContext_ClearRenderTargetView(context, view, color);
    ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)staging, (ID3D11Resource *)target);
    D3D11_MAPPED_SUBRESOURCE map = {0};
    CHECK(ID3D11DeviceContext_Map(context, (ID3D11Resource *)staging, 0, D3D11_MAP_READ, 0, &map));
    int ok = pixels(map.pData, map.RowPitch);
    ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)staging, 0);
    ID3D11RenderTargetView_Release(view);
    ID3D11Texture2D_Release(target);
    ID3D11Texture2D_Release(staging);
    ID3D11DeviceContext_Release(context);
    ID3D11Device_Release(device);
    if (!ok) { fputs("PIXEL_MISMATCH\n", stderr); return 2; }
    printf("PASS readback dx11 bits=%u pixels=153 feature=0x%x\n", (unsigned)(8 * sizeof(void *)), feature);
    return 0;
}
#elif defined(GB_READBACK_12)
#include <d3d12.h>
#ifdef GB_WARP_REFERENCE
#include <dxgi1_4.h>
#endif
int main(void) {
    ID3D12Device *device = NULL;
#ifdef GB_WARP_REFERENCE
    IDXGIFactory4 *factory = NULL;
    CHECK(CreateDXGIFactory1(&IID_IDXGIFactory4, (void **)&factory));
    IDXGIAdapter *warp = NULL;
    CHECK(IDXGIFactory4_EnumWarpAdapter(factory, &IID_IDXGIAdapter, (void **)&warp));
    CHECK(D3D12CreateDevice((IUnknown *)warp, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, (void **)&device));
    IDXGIAdapter_Release(warp);
    IDXGIFactory4_Release(factory);
#else
    CHECK(D3D12CreateDevice(NULL, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, (void **)&device));
#endif
    D3D_FEATURE_LEVEL levels[] = { D3D_FEATURE_LEVEL_12_2, D3D_FEATURE_LEVEL_12_1,
        D3D_FEATURE_LEVEL_12_0, D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0 };
    D3D12_FEATURE_DATA_FEATURE_LEVELS info = { ARRAYSIZE(levels), levels, D3D_FEATURE_LEVEL_11_0 };
    if (FAILED(ID3D12Device_CheckFeatureSupport(device, D3D12_FEATURE_FEATURE_LEVELS, &info, sizeof(info))))
        info.MaxSupportedFeatureLevel = D3D_FEATURE_LEVEL_11_0;
    D3D12_COMMAND_QUEUE_DESC qd = {0};
    ID3D12CommandQueue *queue = NULL;
    ID3D12CommandAllocator *allocator = NULL;
    ID3D12GraphicsCommandList *list = NULL;
    CHECK(ID3D12Device_CreateCommandQueue(device, &qd, &IID_ID3D12CommandQueue, (void **)&queue));
    CHECK(ID3D12Device_CreateCommandAllocator(device, D3D12_COMMAND_LIST_TYPE_DIRECT,
                                              &IID_ID3D12CommandAllocator, (void **)&allocator));
    CHECK(ID3D12Device_CreateCommandList(device, 0, D3D12_COMMAND_LIST_TYPE_DIRECT, allocator, NULL,
                                         &IID_ID3D12GraphicsCommandList, (void **)&list));
    D3D12_HEAP_PROPERTIES heap = { D3D12_HEAP_TYPE_DEFAULT, D3D12_CPU_PAGE_PROPERTY_UNKNOWN,
        D3D12_MEMORY_POOL_UNKNOWN, 1, 1 };
    D3D12_RESOURCE_DESC tex = {0};
    tex.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    tex.Width = WIDTH; tex.Height = HEIGHT; tex.DepthOrArraySize = 1; tex.MipLevels = 1;
    tex.Format = DXGI_FORMAT_R8G8B8A8_UNORM; tex.SampleDesc.Count = 1;
    tex.Flags = D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;
    ID3D12Resource *target = NULL, *readback = NULL;
    CHECK(ID3D12Device_CreateCommittedResource(device, &heap, D3D12_HEAP_FLAG_NONE, &tex,
        D3D12_RESOURCE_STATE_RENDER_TARGET, NULL, &IID_ID3D12Resource, (void **)&target));
    D3D12_DESCRIPTOR_HEAP_DESC rtvs = { D3D12_DESCRIPTOR_HEAP_TYPE_RTV, 1, D3D12_DESCRIPTOR_HEAP_FLAG_NONE, 0 };
    ID3D12DescriptorHeap *rtvHeap = NULL;
    CHECK(ID3D12Device_CreateDescriptorHeap(device, &rtvs, &IID_ID3D12DescriptorHeap, (void **)&rtvHeap));
    D3D12_CPU_DESCRIPTOR_HANDLE rtv = ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(rtvHeap);
    ID3D12Device_CreateRenderTargetView(device, target, NULL, rtv);
    ID3D12GraphicsCommandList_ClearRenderTargetView(list, rtv, color, 0, NULL);

    D3D12_RESOURCE_BARRIER transition = {0};
    transition.Transition.pResource = target;
    transition.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
    transition.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
    ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &transition);
    D3D12_TEXTURE_COPY_LOCATION src = {0}, dest = {0};
    src.pResource = target; src.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
    dest.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
    UINT64 length = 0;
    ID3D12Device_GetCopyableFootprints(device, &tex, 0, 1, 0, &dest.PlacedFootprint, NULL, NULL, &length);
    UINT pitch = dest.PlacedFootprint.Footprint.RowPitch;
    if (length > 1024 * 1024 || pitch < WIDTH * 4 || pitch > length ||
        length < (UINT64)pitch * (HEIGHT - 1) + WIDTH * 4 || dest.PlacedFootprint.Offset) return 3;
    D3D12_RESOURCE_DESC buf = {0};
    buf.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    buf.Width = length; buf.Height = 1; buf.DepthOrArraySize = 1; buf.MipLevels = 1;
    buf.SampleDesc.Count = 1; buf.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    heap.Type = D3D12_HEAP_TYPE_READBACK;
    CHECK(ID3D12Device_CreateCommittedResource(device, &heap, D3D12_HEAP_FLAG_NONE, &buf,
        D3D12_RESOURCE_STATE_COPY_DEST, NULL, &IID_ID3D12Resource, (void **)&readback));
    dest.pResource = readback;
    ID3D12GraphicsCommandList_CopyTextureRegion(list, &dest, 0, 0, 0, &src, NULL);
    CHECK(ID3D12GraphicsCommandList_Close(list));
    ID3D12CommandList *commands[] = { (ID3D12CommandList *)list };
    ID3D12CommandQueue_ExecuteCommandLists(queue, 1, commands);
    ID3D12Fence *fence = NULL;
    CHECK(ID3D12Device_CreateFence(device, 0, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence, (void **)&fence));
    HANDLE event = CreateEventW(NULL, FALSE, FALSE, NULL);
    if (!event) return 4;
    CHECK(ID3D12CommandQueue_Signal(queue, fence, 1));
    CHECK(ID3D12Fence_SetEventOnCompletion(fence, 1, event));
    if (WaitForSingleObject(event, 10000) != WAIT_OBJECT_0 || ID3D12Fence_GetCompletedValue(fence) != 1) return 5;
    CHECK(ID3D12Device_GetDeviceRemovedReason(device));
    D3D12_RANGE range = { 0, (SIZE_T)length };
    void *mapped = NULL;
    CHECK(ID3D12Resource_Map(readback, 0, &range, &mapped));
    int ok = pixels(mapped, pitch);
    range.End = 0;
    ID3D12Resource_Unmap(readback, 0, &range);
    CloseHandle(event);
    ID3D12Fence_Release(fence);
    ID3D12Resource_Release(readback);
    ID3D12Resource_Release(target);
    ID3D12DescriptorHeap_Release(rtvHeap);
    ID3D12GraphicsCommandList_Release(list);
    ID3D12CommandAllocator_Release(allocator);
    ID3D12CommandQueue_Release(queue);
    ID3D12Device_Release(device);
    if (!ok) { fputs("PIXEL_MISMATCH\n", stderr); return 2; }
    printf("PASS readback dx12 bits=64 pixels=153 feature=0x%x\n", info.MaxSupportedFeatureLevel);
    return 0;
}
#else
#error Choose a readback version
#endif
