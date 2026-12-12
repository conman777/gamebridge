/*
 * Account-free x64 Windows DirectX 12 + XeSS (MetalFX 4) 3D PBR performance harness.
 * Exercises the full FEX -> Wine -> vkd3d-proton -> libxess.dll -> KosmicKrisp Metal 4 stack.
 */
#define COBJMACROS
#define WIDL_C_INLINE_WRAPPERS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <initguid.h>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <d3dcompiler.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Minimal Intel XeSS 1.3 C ABI (loaded dynamically from libxess.dll) */
typedef int32_t xess_result_t;
typedef struct { uint32_t x, y; } xess_2d_t;
typedef struct {
    xess_2d_t outputResolution;
    uint32_t qualitySetting;
    uint32_t initFlags;
    uint32_t creationNodeMask;
    uint32_t visibleNodeMask;
    ID3D12Heap *pTempBufferHeap;
    uint64_t bufferHeapOffset;
    ID3D12Heap *pTempTextureHeap;
    uint64_t textureHeapOffset;
    ID3D12PipelineLibrary *pPipelineLibrary;
} xess_d3d12_init_params_t;

typedef struct {
    ID3D12Resource *pColorTexture;
    ID3D12Resource *pVelocityTexture;
    ID3D12Resource *pDepthTexture;
    ID3D12Resource *pExposureScaleTexture;
    ID3D12Resource *pResponsivePixelMaskTexture;
    ID3D12Resource *pOutputTexture;
    float jitterOffsetX, jitterOffsetY, exposureScale;
    uint32_t resetHistory, inputWidth, inputHeight;
    xess_2d_t inputColorBase, inputMotionVectorBase, inputDepthBase;
    xess_2d_t inputResponsiveMaskBase, reservedMask, outputColorBase;
    ID3D12DescriptorHeap *pDescriptorHeap;
    uint32_t descriptorHeapOffset;
} xess_d3d12_execute_params_t;

typedef xess_result_t (*PFN_xessD3D12CreateContext)(ID3D12Device *, void **);
typedef xess_result_t (*PFN_xessD3D12Init)(void *, const xess_d3d12_init_params_t *);
typedef xess_result_t (*PFN_xessGetInputResolution)(void *, const xess_2d_t *, uint32_t, xess_2d_t *);
typedef xess_result_t (*PFN_xessD3D12Execute)(void *, ID3D12GraphicsCommandList *, const xess_d3d12_execute_params_t *);
typedef xess_result_t (*PFN_xessDestroyContext)(void *);

static const char *g_scene_hlsl =
    "cbuffer CB : register(b0) { float4 params; float4 jitter; };\n"
    "struct VOut { float4 pos : SV_Position; float3 nrm : NORMAL; float3 wpos : TEXCOORD0; float3 col : COLOR; };\n"
    "struct POut { float4 color : SV_Target0; float2 mv : SV_Target1; };\n"
    "VOut vs_scene(uint vid : SV_VertexID, uint iid : SV_InstanceID) {\n"
    "  uint corner = (vid % 6 == 0 || vid % 6 == 3) ? 0 : ((vid % 6 == 1) ? 1 : ((vid % 6 == 5) ? 3 : 2));\n"
    "  float u = (corner == 1 || corner == 2) ? 1.0 : -1.0;\n"
    "  float w = (corner >= 2) ? 1.0 : -1.0;\n"
    "  uint face = vid / 6;\n"
    "  float side = (face % 2) ? 1.0 : -1.0;\n"
    "  float3 p = face < 2 ? float3(side, u, w) : (face < 4 ? float3(u, side, w) : float3(u, w, side));\n"
    "  float3 n = face < 2 ? float3(side, 0, 0) : (face < 4 ? float3(0, side, 0) : float3(0, 0, side));\n"
    "  float idx = params.y * 16.0 + (float)iid;\n"
    "  float a = params.x * (0.7 + fmod(idx, 7.0) * 0.13) + idx * 0.37;\n"
    "  float c = cos(a), s = sin(a);\n"
    "  p.xz = float2(c*p.x - s*p.z, s*p.x + c*p.z);\n"
    "  n.xz = float2(c*n.x - s*n.z, s*n.x + c*n.z);\n"
    "  float gx = fmod(idx, 24.0) - 11.5;\n"
    "  float gy = fmod(floor(idx / 24.0), 14.0) - 6.5;\n"
    "  float gz = 1.6 + 0.18 * floor(idx / 336.0) + 0.15 * sin(params.x + idx * 0.1);\n"
    "  float3 wp = float3(gx * 0.13, gy * 0.13, gz) + p * 0.048;\n"
    "  VOut o;\n"
    "  o.pos = float4(wp.x / wp.z + jitter.x, wp.y / wp.z + jitter.y, saturate(1.0 - 0.15 * wp.z), 1.0);\n"
    "  o.nrm = normalize(n);\n"
    "  o.wpos = wp;\n"
    "  o.col = float3(0.25 + 0.75*frac(idx*0.17), 0.30 + 0.70*frac(idx*0.29), 0.35 + 0.65*frac(idx*0.43));\n"
    "  return o;\n"
    "}\n"
    "POut ps_scene(VOut i) {\n"
    "  float3 N = normalize(i.nrm);\n"
    "  float3 V = normalize(-i.wpos);\n"
    "  float3 acc = i.col * 0.08;\n"
    "  [unroll]\n"
    "  for (int l = 0; l < 4; ++l) {\n"
    "    float ang = params.x * 0.9 + (float)l * 1.570796;\n"
    "    float3 L = normalize(float3(cos(ang)*2.0, sin(ang*0.7)*1.5, -1.2) - i.wpos);\n"
    "    float3 H = normalize(L + V);\n"
    "    float ndl = max(dot(N, L), 0.0);\n"
    "    float ndh = max(dot(N, H), 0.0);\n"
    "    float rough = 0.28 + 0.12 * sin(i.wpos.x * 12.0 + i.wpos.y * 12.0);\n"
    "    float a2 = rough * rough;\n"
    "    float d = ndh * ndh * (a2 - 1.0) + 1.0;\n"
    "    float spec = a2 / (3.14159 * d * d + 1e-4);\n"
    "    float3 lcol = float3(1.0 - 0.2*l, 0.7 + 0.1*l, 0.5 + 0.15*l);\n"
    "    acc += (i.col * 0.3183 + spec * 0.25) * lcol * ndl;\n"
    "  }\n"
    "  POut o;\n"
    "  o.color = float4(acc, 1.0);\n"
    "  o.mv = float2(0.0, 0.0);\n"
    "  return o;\n"
    "}\n"
    "struct FSVOut { float4 pos : SV_Position; float2 uv : TEXCOORD0; };\n"
    "FSVOut vs_fs(uint vid : SV_VertexID) {\n"
    "  FSVOut o;\n"
    "  o.uv = float2((vid << 1) & 2, vid & 2);\n"
    "  o.pos = float4(o.uv * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);\n"
    "  return o;\n"
    "}\n"
    "Texture2D<float4> g_tex : register(t0);\n"
    "SamplerState g_smp : register(s0);\n"
    "float4 ps_post(FSVOut i) : SV_Target {\n"
    "  float2 px = jitter.zw;\n"
    "  float4 c = g_tex.Sample(g_smp, i.uv) * 0.50;\n"
    "  c += g_tex.Sample(g_smp, i.uv + float2( px.x, 0.0)) * 0.125;\n"
    "  c += g_tex.Sample(g_smp, i.uv + float2(-px.x, 0.0)) * 0.125;\n"
    "  c += g_tex.Sample(g_smp, i.uv + float2(0.0,  px.y)) * 0.125;\n"
    "  c += g_tex.Sample(g_smp, i.uv + float2(0.0, -px.y)) * 0.125;\n"
    "  return c;\n"
    "}\n"
    "float4 ps_tonemap(FSVOut i) : SV_Target {\n"
    "  float3 c = g_tex.Sample(g_smp, i.uv).rgb;\n"
    "  c = c / (1.0 + c);\n"
    "  c = pow(saturate(c), 1.0 / 2.2);\n"
    "  return float4(c, 1.0);\n"
    "}\n";

static void die(const char *msg, HRESULT hr) {
    fprintf(stderr, "[d3d12-scene] FATAL: %s (hr=0x%08lx)\n", msg, (unsigned long)hr);
    ExitProcess(1);
}

static ID3DBlob *compile(const char *entry, const char *profile) {
    ID3DBlob *blob = NULL, *err = NULL;
    HRESULT hr = D3DCompile(g_scene_hlsl, strlen(g_scene_hlsl), NULL, NULL, NULL,
                            entry, profile, D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, &blob, &err);
    if (err) {
        fprintf(stderr, "[shader %s] %s\n", entry, (const char *)ID3D10Blob_GetBufferPointer(err));
        ID3D10Blob_Release(err);
    }
    if (FAILED(hr) || !blob) die(entry, hr);
    return blob;
}

static ID3D12Resource *create_tex2d(ID3D12Device *dev, uint32_t w, uint32_t h,
                                    DXGI_FORMAT fmt, D3D12_RESOURCE_FLAGS flags,
                                    D3D12_RESOURCE_STATES init_state,
                                    const D3D12_CLEAR_VALUE *cv) {
    D3D12_HEAP_PROPERTIES hp = { D3D12_HEAP_TYPE_DEFAULT, D3D12_CPU_PAGE_PROPERTY_UNKNOWN, D3D12_MEMORY_POOL_UNKNOWN, 1, 1 };
    D3D12_RESOURCE_DESC rd;
    memset(&rd, 0, sizeof(rd));
    rd.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    rd.Width = w; rd.Height = h; rd.DepthOrArraySize = 1; rd.MipLevels = 1;
    rd.Format = fmt; rd.SampleDesc.Count = 1; rd.Flags = flags;
    ID3D12Resource *res = NULL;
    HRESULT hr = ID3D12Device_CreateCommittedResource(dev, &hp, D3D12_HEAP_FLAG_NONE, &rd, init_state, cv, &IID_ID3D12Resource, (void **)&res);
    if (FAILED(hr)) die("CreateCommittedResource tex2d", hr);
    return res;
}

static void barrier_tex(ID3D12GraphicsCommandList *cl, ID3D12Resource *res,
                        D3D12_RESOURCE_STATES before, D3D12_RESOURCE_STATES after) {
    if (before == after) return;
    D3D12_RESOURCE_BARRIER b;
    memset(&b, 0, sizeof(b));
    b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
    b.Transition.pResource = res;
    b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
    b.Transition.StateBefore = before;
    b.Transition.StateAfter = after;
    ID3D12GraphicsCommandList_ResourceBarrier(cl, 1, &b);
}

static LRESULT CALLBACK wnd_proc(HWND w, UINT m, WPARAM wp, LPARAM lp) {
    if (m == WM_DESTROY || (m == WM_KEYDOWN && wp == VK_ESCAPE)) { PostQuitMessage(0); return 0; }
    return DefWindowProcA(w, m, wp, lp);
}

static int cmp_double(const void *a, const void *b) {
    double da = *(const double *)a, db = *(const double *)b;
    return (da > db) - (da < db);
}

int main(int argc, char **argv) {
    uint32_t out_w = 2560, out_h = 1440, max_frames = 180, draws = 300, post_passes = 6, quality = 102;
#ifdef GB_BASELINE
    int use_xess = 0;
#else
    int use_xess = 1;
#endif
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--width") && i+1 < argc) out_w = (uint32_t)atoi(argv[++i]);
        else if (!strcmp(argv[i], "--height") && i+1 < argc) out_h = (uint32_t)atoi(argv[++i]);
        else if (!strcmp(argv[i], "--frames") && i+1 < argc) max_frames = (uint32_t)atoi(argv[++i]);
        else if (!strcmp(argv[i], "--draws") && i+1 < argc) draws = (uint32_t)atoi(argv[++i]);
        else if (!strcmp(argv[i], "--post-passes") && i+1 < argc) post_passes = (uint32_t)atoi(argv[++i]);
        else if (!strcmp(argv[i], "--quality") && i+1 < argc) quality = (uint32_t)atoi(argv[++i]);
        else if (!strcmp(argv[i], "--no-xess")) use_xess = 0;
    }

    WNDCLASSA wc = { 0 };
    wc.lpfnWndProc = wnd_proc;
    wc.hInstance = GetModuleHandleA(NULL);
    wc.lpszClassName = "GameBridgeD3D12Scene";
    RegisterClassA(&wc);
    RECT rc = { 0, 0, (LONG)out_w, (LONG)out_h };
    HWND hwnd = CreateWindowA(wc.lpszClassName, "GameBridge DX12+MetalFX4 Scene",
                              WS_OVERLAPPEDWINDOW | WS_VISIBLE, 40, 40,
                              rc.right - rc.left, rc.bottom - rc.top, NULL, NULL, wc.hInstance, NULL);

    IDXGIFactory4 *fac = NULL;
    HRESULT hr = CreateDXGIFactory1(&IID_IDXGIFactory4, (void **)&fac);
    if (FAILED(hr)) die("CreateDXGIFactory1", hr);

    ID3D12Device *dev = NULL;
    hr = D3D12CreateDevice(NULL, D3D_FEATURE_LEVEL_12_0, &IID_ID3D12Device, (void **)&dev);
    if (FAILED(hr)) die("D3D12CreateDevice", hr);

    D3D12_COMMAND_QUEUE_DESC qd = { D3D12_COMMAND_LIST_TYPE_DIRECT, 0, D3D12_COMMAND_QUEUE_FLAG_NONE, 0 };
    ID3D12CommandQueue *queue = NULL;
    hr = ID3D12Device_CreateCommandQueue(dev, &qd, &IID_ID3D12CommandQueue, (void **)&queue);
    if (FAILED(hr)) die("CreateCommandQueue", hr);

    DXGI_SWAP_CHAIN_DESC1 scd;
    memset(&scd, 0, sizeof(scd));
    scd.Width = out_w; scd.Height = out_h;
    scd.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    scd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    scd.BufferCount = 3;
    scd.SampleDesc.Count = 1;
    scd.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
    IDXGISwapChain1 *sc1 = NULL;
    hr = IDXGIFactory4_CreateSwapChainForHwnd(fac, (IUnknown *)queue, hwnd, &scd, NULL, NULL, &sc1);
    if (FAILED(hr)) die("CreateSwapChainForHwnd", hr);
    IDXGISwapChain3 *sc = NULL;
    hr = IDXGISwapChain1_QueryInterface(sc1, &IID_IDXGISwapChain3, (void **)&sc);
    if (FAILED(hr)) die("IDXGISwapChain3", hr);
    IDXGISwapChain1_Release(sc1);

    /* Optional XeSS -> Apple MetalFX 4 Temporal Scaler */
    void *xess_ctx = NULL;
    PFN_xessD3D12Execute pfn_xess_exec = NULL;
    PFN_xessDestroyContext pfn_xess_destroy = NULL;
    uint32_t in_w = out_w, in_h = out_h;
    if (use_xess) {
        HMODULE xmod = LoadLibraryA("libxess.dll");
        if (xmod) {
            PFN_xessD3D12CreateContext pCreate = (PFN_xessD3D12CreateContext)GetProcAddress(xmod, "xessD3D12CreateContext");
            PFN_xessD3D12Init pInit = (PFN_xessD3D12Init)GetProcAddress(xmod, "xessD3D12Init");
            PFN_xessGetInputResolution pRes = (PFN_xessGetInputResolution)GetProcAddress(xmod, "xessGetInputResolution");
            pfn_xess_exec = (PFN_xessD3D12Execute)GetProcAddress(xmod, "xessD3D12Execute");
            pfn_xess_destroy = (PFN_xessDestroyContext)GetProcAddress(xmod, "xessDestroyContext");
            if (pCreate && pInit && pRes && pfn_xess_exec && pCreate(dev, &xess_ctx) == 0) {
                xess_2d_t out_res = { out_w, out_h }, in_res = { out_w, out_h };
                pRes(xess_ctx, &out_res, quality, &in_res);
                in_w = in_res.x; in_h = in_res.y;
                xess_d3d12_init_params_t ip;
                memset(&ip, 0, sizeof(ip));
                ip.outputResolution = out_res;
                ip.qualitySetting = quality;
                ip.initFlags = (1u << 1); /* XESS_INIT_FLAG_INVERTED_DEPTH */
                if (pInit(xess_ctx, &ip) != 0) { xess_ctx = NULL; in_w = out_w; in_h = out_h; }
            }
        }
    }
    fprintf(stderr, "[d3d12-scene] Render %ux%u -> Output %ux%u | draws=%u post_passes=%u xess=%s\n",
            in_w, in_h, out_w, out_h, draws, post_passes, xess_ctx ? "ON (MetalFX4)" : "OFF");

    /* Descriptors: RTVs (0..2 swapchain, 3 colorA, 4 colorB, 5 mv, 6 mfxOut), DSV (0), SRVs (0 colorA, 1 colorB, 2 mfxOut) */
    D3D12_DESCRIPTOR_HEAP_DESC rtv_hd = { D3D12_DESCRIPTOR_HEAP_TYPE_RTV, 8, D3D12_DESCRIPTOR_HEAP_FLAG_NONE, 0 };
    D3D12_DESCRIPTOR_HEAP_DESC dsv_hd = { D3D12_DESCRIPTOR_HEAP_TYPE_DSV, 1, D3D12_DESCRIPTOR_HEAP_FLAG_NONE, 0 };
    D3D12_DESCRIPTOR_HEAP_DESC srv_hd = { D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV, 4, D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE, 0 };
    ID3D12DescriptorHeap *rtv_heap = NULL, *dsv_heap = NULL, *srv_heap = NULL;
    ID3D12Device_CreateDescriptorHeap(dev, &rtv_hd, &IID_ID3D12DescriptorHeap, (void **)&rtv_heap);
    ID3D12Device_CreateDescriptorHeap(dev, &dsv_hd, &IID_ID3D12DescriptorHeap, (void **)&dsv_heap);
    ID3D12Device_CreateDescriptorHeap(dev, &srv_hd, &IID_ID3D12DescriptorHeap, (void **)&srv_heap);
    UINT rtv_inc = ID3D12Device_GetDescriptorHandleIncrementSize(dev, D3D12_DESCRIPTOR_HEAP_TYPE_RTV);
    UINT srv_inc = ID3D12Device_GetDescriptorHandleIncrementSize(dev, D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);

    D3D12_CPU_DESCRIPTOR_HANDLE rtv0 = ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(rtv_heap);
    D3D12_CPU_DESCRIPTOR_HANDLE dsv0 = ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(dsv_heap);
    D3D12_CPU_DESCRIPTOR_HANDLE srv0_cpu = ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(srv_heap);
    D3D12_GPU_DESCRIPTOR_HANDLE srv0_gpu = ID3D12DescriptorHeap_GetGPUDescriptorHandleForHeapStart(srv_heap);

    ID3D12Resource *bb[3];
    for (UINT i = 0; i < 3; i++) {
        IDXGISwapChain3_GetBuffer(sc, i, &IID_ID3D12Resource, (void **)&bb[i]);
        D3D12_CPU_DESCRIPTOR_HANDLE h = { rtv0.ptr + i * rtv_inc };
        ID3D12Device_CreateRenderTargetView(dev, bb[i], NULL, h);
    }

    D3D12_CLEAR_VALUE cv_col = { DXGI_FORMAT_R16G16B16A16_FLOAT, .Color = { 0.04f, 0.05f, 0.08f, 1.0f } };
    D3D12_CLEAR_VALUE cv_mv  = { DXGI_FORMAT_R16G16_FLOAT, .Color = { 0.0f, 0.0f, 0.0f, 0.0f } };
    D3D12_CLEAR_VALUE cv_dep = { DXGI_FORMAT_D32_FLOAT, .DepthStencil = { 0.0f, 0 } };
    ID3D12Resource *colorA = create_tex2d(dev, in_w, in_h, DXGI_FORMAT_R16G16B16A16_FLOAT, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET, D3D12_RESOURCE_STATE_RENDER_TARGET, &cv_col);
    ID3D12Resource *colorB = create_tex2d(dev, in_w, in_h, DXGI_FORMAT_R16G16B16A16_FLOAT, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE, &cv_col);
    ID3D12Resource *mvTex  = create_tex2d(dev, in_w, in_h, DXGI_FORMAT_R16G16_FLOAT, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET, D3D12_RESOURCE_STATE_RENDER_TARGET, &cv_mv);
    ID3D12Resource *depTex = create_tex2d(dev, in_w, in_h, DXGI_FORMAT_R32_TYPELESS, D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL, D3D12_RESOURCE_STATE_DEPTH_WRITE, &cv_dep);
    ID3D12Resource *mfxOut = create_tex2d(dev, out_w, out_h, DXGI_FORMAT_R16G16B16A16_FLOAT, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS | D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET, D3D12_RESOURCE_STATE_UNORDERED_ACCESS, &cv_col);

    D3D12_CPU_DESCRIPTOR_HANDLE rtvA = { rtv0.ptr + 3 * rtv_inc };
    D3D12_CPU_DESCRIPTOR_HANDLE rtvB = { rtv0.ptr + 4 * rtv_inc };
    D3D12_CPU_DESCRIPTOR_HANDLE rtvMV = { rtv0.ptr + 5 * rtv_inc };
    ID3D12Device_CreateRenderTargetView(dev, colorA, NULL, rtvA);
    ID3D12Device_CreateRenderTargetView(dev, colorB, NULL, rtvB);
    ID3D12Device_CreateRenderTargetView(dev, mvTex, NULL, rtvMV);

    D3D12_DEPTH_STENCIL_VIEW_DESC dsvd = { DXGI_FORMAT_D32_FLOAT, D3D12_DSV_DIMENSION_TEXTURE2D, D3D12_DSV_FLAG_NONE, .Texture2D = { 0 } };
    ID3D12Device_CreateDepthStencilView(dev, depTex, &dsvd, dsv0);

    D3D12_SHADER_RESOURCE_VIEW_DESC srvd;
    memset(&srvd, 0, sizeof(srvd));
    srvd.Format = DXGI_FORMAT_R16G16B16A16_FLOAT;
    srvd.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
    srvd.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
    srvd.Texture2D.MipLevels = 1;
    D3D12_CPU_DESCRIPTOR_HANDLE srvA_c = { srv0_cpu.ptr + 0 * srv_inc };
    D3D12_CPU_DESCRIPTOR_HANDLE srvB_c = { srv0_cpu.ptr + 1 * srv_inc };
    D3D12_CPU_DESCRIPTOR_HANDLE srvM_c = { srv0_cpu.ptr + 2 * srv_inc };
    D3D12_GPU_DESCRIPTOR_HANDLE srvA_g = { srv0_gpu.ptr + 0 * srv_inc };
    D3D12_GPU_DESCRIPTOR_HANDLE srvB_g = { srv0_gpu.ptr + 1 * srv_inc };
    D3D12_GPU_DESCRIPTOR_HANDLE srvM_g = { srv0_gpu.ptr + 2 * srv_inc };
    ID3D12Device_CreateShaderResourceView(dev, colorA, &srvd, srvA_c);
    ID3D12Device_CreateShaderResourceView(dev, colorB, &srvd, srvB_c);
    ID3D12Device_CreateShaderResourceView(dev, mfxOut, &srvd, srvM_c);

    /* Root signature: 8 root constants (b0) + 1 SRV table (t0) + 1 static linear sampler (s0) */
    D3D12_DESCRIPTOR_RANGE range = { D3D12_DESCRIPTOR_RANGE_TYPE_SRV, 1, 0, 0, D3D12_DESCRIPTOR_RANGE_OFFSET_APPEND };
    D3D12_ROOT_PARAMETER rparams[2];
    memset(rparams, 0, sizeof(rparams));
    rparams[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
    rparams[0].Constants.ShaderRegister = 0; rparams[0].Constants.Num32BitValues = 8;
    rparams[0].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
    rparams[1].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
    rparams[1].DescriptorTable.NumDescriptorRanges = 1;
    rparams[1].DescriptorTable.pDescriptorRanges = &range;
    rparams[1].ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;

    D3D12_STATIC_SAMPLER_DESC ssmp;
    memset(&ssmp, 0, sizeof(ssmp));
    ssmp.Filter = D3D12_FILTER_MIN_MAG_MIP_LINEAR;
    ssmp.AddressU = ssmp.AddressV = ssmp.AddressW = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
    ssmp.MaxLOD = 1.0f;
    ssmp.ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;

    D3D12_ROOT_SIGNATURE_DESC rsd = { 2, rparams, 1, &ssmp, D3D12_ROOT_SIGNATURE_FLAG_NONE };
    ID3DBlob *rs_blob = NULL, *rs_err = NULL;
    hr = D3D12SerializeRootSignature(&rsd, D3D_ROOT_SIGNATURE_VERSION_1, &rs_blob, &rs_err);
    if (FAILED(hr)) die("D3D12SerializeRootSignature", hr);
    ID3D12RootSignature *rs = NULL;
    hr = ID3D12Device_CreateRootSignature(dev, 0, ID3D10Blob_GetBufferPointer(rs_blob), ID3D10Blob_GetBufferSize(rs_blob), &IID_ID3D12RootSignature, (void **)&rs);
    if (FAILED(hr)) die("CreateRootSignature", hr);
    ID3D10Blob_Release(rs_blob);

    /* Compile shaders & create 3 PSOs */
    ID3DBlob *vs_s = compile("vs_scene", "vs_5_0");
    ID3DBlob *ps_s = compile("ps_scene", "ps_5_0");
    ID3DBlob *vs_f = compile("vs_fs", "vs_5_0");
    ID3DBlob *ps_p = compile("ps_post", "ps_5_0");
    ID3DBlob *ps_t = compile("ps_tonemap", "ps_5_0");

    D3D12_GRAPHICS_PIPELINE_STATE_DESC pd;
    memset(&pd, 0, sizeof(pd));
    pd.pRootSignature = rs;
    pd.VS.pShaderBytecode = ID3D10Blob_GetBufferPointer(vs_s); pd.VS.BytecodeLength = ID3D10Blob_GetBufferSize(vs_s);
    pd.PS.pShaderBytecode = ID3D10Blob_GetBufferPointer(ps_s); pd.PS.BytecodeLength = ID3D10Blob_GetBufferSize(ps_s);
    pd.BlendState.RenderTarget[0].RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
    pd.BlendState.RenderTarget[1].RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
    pd.SampleMask = UINT_MAX;
    pd.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
    pd.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
    pd.DepthStencilState.DepthEnable = TRUE;
    pd.DepthStencilState.DepthWriteMask = D3D12_DEPTH_WRITE_MASK_ALL;
    pd.DepthStencilState.DepthFunc = D3D12_COMPARISON_FUNC_GREATER_EQUAL;
    pd.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
    pd.NumRenderTargets = 2;
    pd.RTVFormats[0] = DXGI_FORMAT_R16G16B16A16_FLOAT;
    pd.RTVFormats[1] = DXGI_FORMAT_R16G16_FLOAT;
    pd.DSVFormat = DXGI_FORMAT_D32_FLOAT;
    pd.SampleDesc.Count = 1;
    ID3D12PipelineState *pso_scene = NULL, *pso_post = NULL, *pso_tm = NULL;
    hr = ID3D12Device_CreateGraphicsPipelineState(dev, &pd, &IID_ID3D12PipelineState, (void **)&pso_scene);
    if (FAILED(hr)) die("CreatePSO scene", hr);

    pd.VS.pShaderBytecode = ID3D10Blob_GetBufferPointer(vs_f); pd.VS.BytecodeLength = ID3D10Blob_GetBufferSize(vs_f);
    pd.PS.pShaderBytecode = ID3D10Blob_GetBufferPointer(ps_p); pd.PS.BytecodeLength = ID3D10Blob_GetBufferSize(ps_p);
    pd.DepthStencilState.DepthEnable = FALSE;
    pd.NumRenderTargets = 1;
    pd.RTVFormats[0] = DXGI_FORMAT_R16G16B16A16_FLOAT;
    pd.RTVFormats[1] = DXGI_FORMAT_UNKNOWN;
    pd.DSVFormat = DXGI_FORMAT_UNKNOWN;
    hr = ID3D12Device_CreateGraphicsPipelineState(dev, &pd, &IID_ID3D12PipelineState, (void **)&pso_post);
    if (FAILED(hr)) die("CreatePSO post", hr);

    pd.PS.pShaderBytecode = ID3D10Blob_GetBufferPointer(ps_t); pd.PS.BytecodeLength = ID3D10Blob_GetBufferSize(ps_t);
    pd.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;
    hr = ID3D12Device_CreateGraphicsPipelineState(dev, &pd, &IID_ID3D12PipelineState, (void **)&pso_tm);
    if (FAILED(hr)) die("CreatePSO tonemap", hr);

    /* 3-deep command allocators + fence */
    ID3D12CommandAllocator *allocs[3];
    for (UINT i = 0; i < 3; i++)
        ID3D12Device_CreateCommandAllocator(dev, D3D12_COMMAND_LIST_TYPE_DIRECT, &IID_ID3D12CommandAllocator, (void **)&allocs[i]);
    ID3D12GraphicsCommandList *cl = NULL;
    ID3D12Device_CreateCommandList(dev, 0, D3D12_COMMAND_LIST_TYPE_DIRECT, allocs[0], NULL, &IID_ID3D12GraphicsCommandList, (void **)&cl);
    ID3D12GraphicsCommandList_Close(cl);

    ID3D12Fence *fence = NULL;
    ID3D12Device_CreateFence(dev, 0, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence, (void **)&fence);
    HANDLE fevt = CreateEventA(NULL, FALSE, FALSE, NULL);
    UINT64 fvals[3] = { 0, 0, 0 }, cur_fv = 0;

    LARGE_INTEGER freq, t_prev, t_now;
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&t_prev);
    double *frame_ms_arr = (double *)calloc(max_frames, sizeof(double));
    uint32_t recorded = 0;

    D3D12_RESOURCE_STATES stA = D3D12_RESOURCE_STATE_RENDER_TARGET;
    D3D12_RESOURCE_STATES stB = D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE;
    D3D12_RESOURCE_STATES stMV = D3D12_RESOURCE_STATE_RENDER_TARGET;
    D3D12_RESOURCE_STATES stDep = D3D12_RESOURCE_STATE_DEPTH_WRITE;
    D3D12_RESOURCE_STATES stOut = D3D12_RESOURCE_STATE_UNORDERED_ACCESS;

    for (uint32_t f = 0; f < max_frames; f++) {
        MSG msg;
        while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) {
            if (msg.message == WM_QUIT) goto done;
            TranslateMessage(&msg); DispatchMessageA(&msg);
        }

        UINT bi = IDXGISwapChain3_GetCurrentBackBufferIndex(sc);
        if (fvals[bi] && ID3D12Fence_GetCompletedValue(fence) < fvals[bi]) {
            ID3D12Fence_SetEventOnCompletion(fence, fvals[bi], fevt);
            WaitForSingleObject(fevt, INFINITE);
        }

        ID3D12CommandAllocator_Reset(allocs[bi]);
        ID3D12GraphicsCommandList_Reset(cl, allocs[bi], NULL);
        ID3D12GraphicsCommandList_SetGraphicsRootSignature(cl, rs);
        ID3D12GraphicsCommandList_SetDescriptorHeaps(cl, 1, &srv_heap);

        /* Pass 1: 3D PBR Scene (N separate draw calls) */
        barrier_tex(cl, colorA, stA, D3D12_RESOURCE_STATE_RENDER_TARGET); stA = D3D12_RESOURCE_STATE_RENDER_TARGET;
        barrier_tex(cl, mvTex, stMV, D3D12_RESOURCE_STATE_RENDER_TARGET); stMV = D3D12_RESOURCE_STATE_RENDER_TARGET;
        barrier_tex(cl, depTex, stDep, D3D12_RESOURCE_STATE_DEPTH_WRITE); stDep = D3D12_RESOURCE_STATE_DEPTH_WRITE;

        D3D12_CPU_DESCRIPTOR_HANDLE mrts[2] = { rtvA, rtvMV };
        ID3D12GraphicsCommandList_OMSetRenderTargets(cl, 2, mrts, FALSE, &dsv0);
        ID3D12GraphicsCommandList_ClearRenderTargetView(cl, rtvA, cv_col.Color, 0, NULL);
        ID3D12GraphicsCommandList_ClearRenderTargetView(cl, rtvMV, cv_mv.Color, 0, NULL);
        ID3D12GraphicsCommandList_ClearDepthStencilView(cl, dsv0, D3D12_CLEAR_FLAG_DEPTH, 0.0f, 0, 0, NULL);

        D3D12_VIEWPORT vp_in = { 0, 0, (float)in_w, (float)in_h, 0, 1 };
        D3D12_RECT sc_in = { 0, 0, (LONG)in_w, (LONG)in_h };
        ID3D12GraphicsCommandList_RSSetViewports(cl, 1, &vp_in);
        ID3D12GraphicsCommandList_RSSetScissorRects(cl, 1, &sc_in);
        ID3D12GraphicsCommandList_SetPipelineState(cl, pso_scene);
        ID3D12GraphicsCommandList_IASetPrimitiveTopology(cl, D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);

        float t_sec = (float)f * 0.016f;
        float jx = (((f & 1) ? 0.25f : -0.25f)) / (float)in_w;
        float jy = (((f & 2) ? 0.25f : -0.25f)) / (float)in_h;
        for (uint32_t d = 0; d < draws; d++) {
            float cbuf[8] = { t_sec, (float)d, 0, 0, jx, jy, 1.0f / (float)in_w, 1.0f / (float)in_h };
            ID3D12GraphicsCommandList_SetGraphicsRoot32BitConstants(cl, 0, 8, cbuf, 0);
            ID3D12GraphicsCommandList_DrawInstanced(cl, 36, 16, 0, 0);
        }

        /* Pass 2: Post-processing ping-pong passes with barriers */
        ID3D12GraphicsCommandList_SetPipelineState(cl, pso_post);
        float cbuf_p[8] = { t_sec, 0, 0, 0, 0, 0, 1.0f / (float)in_w, 1.0f / (float)in_h };
        ID3D12GraphicsCommandList_SetGraphicsRoot32BitConstants(cl, 0, 8, cbuf_p, 0);
        int cur_is_A = 1;
        for (uint32_t p = 0; p < post_passes; p++) {
            if (cur_is_A) {
                barrier_tex(cl, colorA, stA, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE); stA = D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE;
                barrier_tex(cl, colorB, stB, D3D12_RESOURCE_STATE_RENDER_TARGET); stB = D3D12_RESOURCE_STATE_RENDER_TARGET;
                ID3D12GraphicsCommandList_OMSetRenderTargets(cl, 1, &rtvB, FALSE, NULL);
                ID3D12GraphicsCommandList_SetGraphicsRootDescriptorTable(cl, 1, srvA_g);
            } else {
                barrier_tex(cl, colorB, stB, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE); stB = D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE;
                barrier_tex(cl, colorA, stA, D3D12_RESOURCE_STATE_RENDER_TARGET); stA = D3D12_RESOURCE_STATE_RENDER_TARGET;
                ID3D12GraphicsCommandList_OMSetRenderTargets(cl, 1, &rtvA, FALSE, NULL);
                ID3D12GraphicsCommandList_SetGraphicsRootDescriptorTable(cl, 1, srvB_g);
            }
            ID3D12GraphicsCommandList_DrawInstanced(cl, 3, 1, 0, 0);
            cur_is_A = !cur_is_A;
        }

        ID3D12Resource *finalColor = cur_is_A ? colorA : colorB;
        D3D12_RESOURCE_STATES *stFinal = cur_is_A ? &stA : &stB;
        D3D12_GPU_DESCRIPTOR_HANDLE srvFinal = cur_is_A ? srvA_g : srvB_g;

        /* Pass 3: Apple MetalFX 4 Temporal Upscaler via libxess.dll */
        if (xess_ctx) {
            barrier_tex(cl, finalColor, *stFinal, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE); *stFinal = D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;
            barrier_tex(cl, mvTex, stMV, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE); stMV = D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;
            barrier_tex(cl, depTex, stDep, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE); stDep = D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;
            barrier_tex(cl, mfxOut, stOut, D3D12_RESOURCE_STATE_UNORDERED_ACCESS); stOut = D3D12_RESOURCE_STATE_UNORDERED_ACCESS;

            xess_d3d12_execute_params_t ep;
            memset(&ep, 0, sizeof(ep));
            ep.pColorTexture = finalColor;
            ep.pVelocityTexture = mvTex;
            ep.pDepthTexture = depTex;
            ep.pOutputTexture = mfxOut;
            ep.jitterOffsetX = jx * (float)in_w;
            ep.jitterOffsetY = jy * (float)in_h;
            ep.exposureScale = 1.0f;
            ep.resetHistory = (f == 0) ? 1 : 0;
            ep.inputWidth = in_w;
            ep.inputHeight = in_h;
            if (pfn_xess_exec(xess_ctx, cl, &ep) != 0)
                die("xessD3D12Execute", E_FAIL);

            barrier_tex(cl, mfxOut, stOut, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE); stOut = D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE;
            srvFinal = srvM_g;
        } else {
            barrier_tex(cl, finalColor, *stFinal, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE); *stFinal = D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE;
        }

        /* Pass 4: Tonemap to Swapchain Backbuffer */
        barrier_tex(cl, bb[bi], D3D12_RESOURCE_STATE_PRESENT, D3D12_RESOURCE_STATE_RENDER_TARGET);
        D3D12_CPU_DESCRIPTOR_HANDLE bbh = { rtv0.ptr + bi * rtv_inc };
        D3D12_VIEWPORT vp_out = { 0, 0, (float)out_w, (float)out_h, 0, 1 };
        D3D12_RECT sc_out = { 0, 0, (LONG)out_w, (LONG)out_h };
        ID3D12GraphicsCommandList_RSSetViewports(cl, 1, &vp_out);
        ID3D12GraphicsCommandList_RSSetScissorRects(cl, 1, &sc_out);
        ID3D12GraphicsCommandList_OMSetRenderTargets(cl, 1, &bbh, FALSE, NULL);
        ID3D12GraphicsCommandList_SetPipelineState(cl, pso_tm);
        ID3D12GraphicsCommandList_SetGraphicsRootDescriptorTable(cl, 1, srvFinal);
        ID3D12GraphicsCommandList_DrawInstanced(cl, 3, 1, 0, 0);
        barrier_tex(cl, bb[bi], D3D12_RESOURCE_STATE_RENDER_TARGET, D3D12_RESOURCE_STATE_PRESENT);

        ID3D12GraphicsCommandList_Close(cl);
        ID3D12CommandList *lists[1] = { (ID3D12CommandList *)cl };
        ID3D12CommandQueue_ExecuteCommandLists(queue, 1, lists);
        hr = IDXGISwapChain3_Present(sc, 0, 0);
        if (FAILED(hr) || hr == DXGI_STATUS_OCCLUDED) die("Present", hr);

        cur_fv++;
        ID3D12CommandQueue_Signal(queue, fence, cur_fv);
        fvals[bi] = cur_fv;

        QueryPerformanceCounter(&t_now);
        double dt = (double)(t_now.QuadPart - t_prev.QuadPart) * 1000.0 / (double)freq.QuadPart;
        t_prev = t_now;
        if (f >= 10) frame_ms_arr[recorded++] = dt;
    }

done:
    if (cur_fv && ID3D12Fence_GetCompletedValue(fence) < cur_fv) {
        ID3D12Fence_SetEventOnCompletion(fence, cur_fv, fevt);
        WaitForSingleObject(fevt, INFINITE);
    }
    if (recorded > 0) {
        double sum = 0;
        for (uint32_t i = 0; i < recorded; i++) sum += frame_ms_arr[i];
        qsort(frame_ms_arr, recorded, sizeof(double), cmp_double);
        double avg = sum / recorded;
        double p50 = frame_ms_arr[recorded / 2];
        double p95 = frame_ms_arr[(uint32_t)(recorded * 0.95)];
        double p99 = frame_ms_arr[(uint32_t)(recorded * 0.99)];
        printf("[d3d12-scene] %u frames: %.1f FPS (avg %.2f ms | p50 %.2f ms | p95 %.2f ms | p99 %.2f ms)\n",
               recorded, 1000.0 / avg, avg, p50, p95, p99);
    }
    if (xess_ctx && pfn_xess_destroy) pfn_xess_destroy(xess_ctx);
    return 0;
}
