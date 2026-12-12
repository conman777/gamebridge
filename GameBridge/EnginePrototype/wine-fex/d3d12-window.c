/* A small, deterministic D3D12 swap chain check. No game or user files.
 * Draw a moving cyan quadrant on navy, verify every back-buffer pixel,
 * then require a successful Present. Each frame uses the current buffer. */
#define COBJMACROS
#define WIDL_C_INLINE_WRAPPERS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <initguid.h>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <d3dcompiler.h>
#include <stdio.h>

#define CHECK(expr) do { HRESULT hr = (expr); if (hr != S_OK) { \
    fprintf(stderr, "D3D12_WINDOW_FAILED line=%d hr=0x%08lx\n", __LINE__, (unsigned long)hr); return 1; } } while (0)

enum { WIDTH = 160, HEIGHT = 96, BUFFERS = 2 };
static const char shader[] =
    "float4 vs(uint id : SV_VertexID) : SV_Position {"
    " return float4(id == 1 ? 3.0 : -1.0, id == 2 ? 3.0 : -1.0, 0.5, 1); }"
    "float4 ps() : SV_Target { return float4(0,1,1,1); }";

static void transition(ID3D12GraphicsCommandList *list, ID3D12Resource *buffer,
                       D3D12_RESOURCE_STATES before, D3D12_RESOURCE_STATES after)
{
    D3D12_RESOURCE_BARRIER barrier = {0};
    barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
    barrier.Transition.pResource = buffer;
    barrier.Transition.StateBefore = before;
    barrier.Transition.StateAfter = after;
    ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &barrier);
}

static int verify(const BYTE *base, UINT pitch, const RECT *rect, UINT frame)
{
    if (!base) return 0;
    for (int y = 0; y < HEIGHT; ++y) {
        const BYTE *p = base + pitch * y;
        for (int x = 0; x < WIDTH; ++x, p += 4) {
            BOOL inside = rect->left <= x && x < rect->right && rect->top <= y && y < rect->bottom;
            if (p[0] || p[1] != (inside ? 255 : 0) || p[2] != (inside ? 255 : 51) || p[3] != 255) {
                fprintf(stderr, "PIXEL_MISMATCH frame=%u x=%d y=%d rgba=%u,%u,%u,%u\n",
                        frame, x, y, p[0], p[1], p[2], p[3]);
                return 0;
            }
        }
    }
    return 1;
}

int main(void)
{
    HWND window = CreateWindowExA(0, "STATIC", "GameBridge DirectX 12 check", WS_OVERLAPPEDWINDOW,
        CW_USEDEFAULT, CW_USEDEFAULT, WIDTH * 2, HEIGHT * 2, NULL, NULL, GetModuleHandleW(NULL), NULL);
    if (!window) return 2;
    ID3D12Device *device = NULL;
    ID3D12CommandQueue *queue = NULL;
    IDXGIFactory4 *factory = NULL;
    IDXGISwapChain1 *initial = NULL;
    IDXGISwapChain3 *swap = NULL;
    D3D12_COMMAND_QUEUE_DESC qd = {0};
    CHECK(CreateDXGIFactory1(&IID_IDXGIFactory4, (void **)&factory));
#ifdef GB_WARP_REFERENCE
    IDXGIAdapter *warp = NULL;
    CHECK(IDXGIFactory4_EnumWarpAdapter(factory, &IID_IDXGIAdapter, (void **)&warp));
    CHECK(D3D12CreateDevice((IUnknown *)warp, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, (void **)&device));
    IDXGIAdapter_Release(warp);
#else
    CHECK(D3D12CreateDevice(NULL, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, (void **)&device));
#endif
    CHECK(ID3D12Device_CreateCommandQueue(device, &qd, &IID_ID3D12CommandQueue, (void **)&queue));
    DXGI_SWAP_CHAIN_DESC1 desc = {.Width = WIDTH, .Height = HEIGHT, .Format = DXGI_FORMAT_R8G8B8A8_UNORM,
        .SampleDesc.Count = 1, .BufferCount = BUFFERS, .BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT,
        .SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD};
    CHECK(IDXGIFactory4_CreateSwapChainForHwnd(factory, (IUnknown *)queue, window, &desc, NULL, NULL, &initial));
    CHECK(IDXGISwapChain1_QueryInterface(initial, &IID_IDXGISwapChain3, (void **)&swap));
    IDXGISwapChain1_Release(initial);

    ID3DBlob *sig = NULL, *vs = NULL, *ps = NULL;
    ID3D12RootSignature *root = NULL;
    ID3D12PipelineState *pipeline = NULL;
    D3D12_ROOT_SIGNATURE_DESC rs = {0};
    CHECK(D3D12SerializeRootSignature(&rs, D3D_ROOT_SIGNATURE_VERSION_1, &sig, NULL));
    CHECK(ID3D12Device_CreateRootSignature(device, 0, ID3D10Blob_GetBufferPointer(sig),
          ID3D10Blob_GetBufferSize(sig), &IID_ID3D12RootSignature, (void **)&root));
    CHECK(D3DCompile(shader, sizeof(shader)-1, NULL, NULL, NULL, "vs", "vs_5_0", 0, 0, &vs, NULL));
    CHECK(D3DCompile(shader, sizeof(shader)-1, NULL, NULL, NULL, "ps", "ps_5_0", 0, 0, &ps, NULL));
    D3D12_GRAPHICS_PIPELINE_STATE_DESC pd = {0};
    pd.pRootSignature = root;
    pd.VS = (D3D12_SHADER_BYTECODE){ ID3D10Blob_GetBufferPointer(vs), ID3D10Blob_GetBufferSize(vs) };
    pd.PS = (D3D12_SHADER_BYTECODE){ ID3D10Blob_GetBufferPointer(ps), ID3D10Blob_GetBufferSize(ps) };
    pd.BlendState.RenderTarget[0].RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
    pd.SampleMask = UINT_MAX;
    pd.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
    pd.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
    pd.RasterizerState.DepthClipEnable = TRUE;
    pd.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
    pd.NumRenderTargets = 1;
    pd.RTVFormats[0] = desc.Format;
    pd.SampleDesc.Count = 1;
    CHECK(ID3D12Device_CreateGraphicsPipelineState(device, &pd, &IID_ID3D12PipelineState, (void **)&pipeline));
    ID3D10Blob_Release(sig);
    ID3D10Blob_Release(vs);
    ID3D10Blob_Release(ps);

    ID3D12CommandAllocator *allocator = NULL;
    ID3D12GraphicsCommandList *list = NULL;
    ID3D12DescriptorHeap *views = NULL;
    ID3D12Fence *fence = NULL;
    HANDLE event = CreateEventW(NULL, FALSE, FALSE, NULL);
    if (!event) return 3;
    D3D12_DESCRIPTOR_HEAP_DESC viewDesc = {.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV, .NumDescriptors = 1};
    CHECK(ID3D12Device_CreateDescriptorHeap(device, &viewDesc, &IID_ID3D12DescriptorHeap, (void **)&views));
    D3D12_CPU_DESCRIPTOR_HANDLE view = ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(views);
    CHECK(ID3D12Device_CreateCommandAllocator(device, D3D12_COMMAND_LIST_TYPE_DIRECT,
          &IID_ID3D12CommandAllocator, (void **)&allocator));
    CHECK(ID3D12Device_CreateCommandList(device, 0, D3D12_COMMAND_LIST_TYPE_DIRECT, allocator, pipeline,
          &IID_ID3D12GraphicsCommandList, (void **)&list));
    CHECK(ID3D12Device_CreateFence(device, 0, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence, (void **)&fence));

    /* Deliberately include row padding. Do not compare padding bytes. */
    const UINT pitch = (WIDTH * 4 + 255) & ~255u;
    D3D12_HEAP_PROPERTIES heap = {.Type = D3D12_HEAP_TYPE_READBACK, .CreationNodeMask = 1, .VisibleNodeMask = 1};
    D3D12_RESOURCE_DESC buffer = {.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER, .Width = pitch * HEIGHT,
        .Height = 1, .DepthOrArraySize = 1, .MipLevels = 1, .SampleDesc.Count = 1, .Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR};
    D3D12_TEXTURE_COPY_LOCATION copy = {.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT};
    copy.PlacedFootprint.Footprint = (D3D12_SUBRESOURCE_FOOTPRINT){desc.Format, WIDTH, HEIGHT, 1, pitch};
    CHECK(ID3D12Device_CreateCommittedResource(device, &heap, D3D12_HEAP_FLAG_NONE, &buffer,
          D3D12_RESOURCE_STATE_COPY_DEST, NULL, &IID_ID3D12Resource, (void **)&copy.pResource));
    D3D12_VIEWPORT viewport = {0, 0, WIDTH, HEIGHT, 0, 1};
    const FLOAT clear[] = {0, 0, .2f, 1};
    ShowWindow(window, SW_SHOW);
    for (UINT frame = 0; frame < 4; ++frame) {
        MSG msg;
        while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) {
            if (msg.message == WM_QUIT) return 4;
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        if (!IsWindowVisible(window) || IsIconic(window)) return 4;
        if (frame) {
            CHECK(ID3D12CommandAllocator_Reset(allocator));
            CHECK(ID3D12GraphicsCommandList_Reset(list, allocator, pipeline));
        }
        D3D12_TEXTURE_COPY_LOCATION src = {.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX};
        UINT index = IDXGISwapChain3_GetCurrentBackBufferIndex(swap);
        CHECK(IDXGISwapChain3_GetBuffer(swap, index, &IID_ID3D12Resource, (void **)&src.pResource));
        ID3D12Device_CreateRenderTargetView(device, src.pResource, NULL, view);
        LONG x = (frame % 2) * (WIDTH / 2), y = (frame / 2) * (HEIGHT / 2);
        RECT clip = {x, y, x + WIDTH / 2, y + HEIGHT / 2};
        transition(list, src.pResource, D3D12_RESOURCE_STATE_PRESENT, D3D12_RESOURCE_STATE_RENDER_TARGET);
        ID3D12GraphicsCommandList_SetGraphicsRootSignature(list, root);
        ID3D12GraphicsCommandList_RSSetViewports(list, 1, &viewport);
        ID3D12GraphicsCommandList_RSSetScissorRects(list, 1, &clip);
        ID3D12GraphicsCommandList_OMSetRenderTargets(list, 1, &view, TRUE, NULL);
        ID3D12GraphicsCommandList_ClearRenderTargetView(list, view, clear, 0, NULL);
        ID3D12GraphicsCommandList_IASetPrimitiveTopology(list, D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
        ID3D12GraphicsCommandList_DrawInstanced(list, 3, 1, 0, 0);
        transition(list, src.pResource, D3D12_RESOURCE_STATE_RENDER_TARGET, D3D12_RESOURCE_STATE_COPY_SOURCE);
        ID3D12GraphicsCommandList_CopyTextureRegion(list, &copy, 0, 0, 0, &src, NULL);
        transition(list, src.pResource, D3D12_RESOURCE_STATE_COPY_SOURCE, D3D12_RESOURCE_STATE_PRESENT);
        CHECK(ID3D12GraphicsCommandList_Close(list));
        ID3D12CommandList *commands[] = {(ID3D12CommandList *)list};
        ID3D12CommandQueue_ExecuteCommandLists(queue, 1, commands);
        CHECK(ID3D12CommandQueue_Signal(queue, fence, frame+1));
        CHECK(ID3D12Fence_SetEventOnCompletion(fence, frame+1, event));
        if (WaitForSingleObject(event, 5000) != WAIT_OBJECT_0 || ID3D12Fence_GetCompletedValue(fence) != frame+1)
            return 5;
        CHECK(ID3D12Device_GetDeviceRemovedReason(device));
        D3D12_RANGE range = {0, pitch * HEIGHT};
        void *data = NULL;
        CHECK(ID3D12Resource_Map(copy.pResource, 0, &range, &data));
        int match = verify(data, pitch, &clip, frame);
        range.End = 0;
        ID3D12Resource_Unmap(copy.pResource, 0, &range);
        ID3D12Resource_Release(src.pResource);
        if (!match) return 6;
        CHECK(IDXGISwapChain3_Present(swap, 1, 0));
    }
    CloseHandle(event);
    ID3D12Fence_Release(fence);
    ID3D12Resource_Release(copy.pResource);
    ID3D12DescriptorHeap_Release(views);
    ID3D12GraphicsCommandList_Release(list);
    ID3D12CommandAllocator_Release(allocator);
    ID3D12PipelineState_Release(pipeline);
    ID3D12RootSignature_Release(root);
    IDXGISwapChain3_Release(swap);
    IDXGIFactory4_Release(factory);
    ID3D12CommandQueue_Release(queue);
    ID3D12Device_Release(device);
    DestroyWindow(window);
    puts("PASS present dx12 bits=64 frames=4 pixels=61440");
    return 0;
}
