/*
 * GameBridge pure-ARM64EC libxess.dll -> Apple MetalFX 4 Temporal Scaler bridge.
 *
 * Implements the Intel XeSS D3D12 C ABI on top of vkd3d-proton (ID3D12DXVKInteropDevice1)
 * and KosmicKrisp's MetalFX 4 command-buffer hook (vkCmdInsertDebugUtilsLabelEXT).
 */
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <initguid.h>
#include <d3d12.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Vulkan minimal types */
typedef void *VkInstance;
typedef void *VkPhysicalDevice;
typedef void *VkDevice;
typedef void *VkQueue;
typedef void *VkCommandBuffer;
typedef uint64_t VkImage;
typedef uint32_t VkFormat;
typedef uint32_t VkImageLayout;
typedef void (*PFN_vkVoidFunction)(void);

typedef struct VkDebugUtilsLabelEXT {
    uint32_t sType; /* 1000128002 */
    const void *pNext;
    const char *pLabelName;
    float color[4];
} VkDebugUtilsLabelEXT;

typedef PFN_vkVoidFunction (WINAPI *PFN_vkGetInstanceProcAddr)(VkInstance, const char *);
typedef PFN_vkVoidFunction (WINAPI *PFN_vkGetDeviceProcAddr)(VkDevice, const char *);
typedef void (WINAPI *PFN_vkCmdInsertDebugUtilsLabelEXT)(VkCommandBuffer, const VkDebugUtilsLabelEXT *);

/* vkd3d-proton ID3D12DXVKInteropDevice1 {902d8115-59eb-4406-9518-fe00f991ee65} */
DEFINE_GUID(IID_ID3D12DXVKInteropDevice1,
    0x902d8115, 0x59eb, 0x4406, 0x95, 0x18, 0xfe, 0x00, 0xf9, 0x91, 0xee, 0x65);

typedef struct ID3D12DXVKInteropDevice1 ID3D12DXVKInteropDevice1;
typedef struct ID3D12DXVKInteropDevice1Vtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(ID3D12DXVKInteropDevice1 *, REFIID, void **);
    ULONG   (STDMETHODCALLTYPE *AddRef)(ID3D12DXVKInteropDevice1 *);
    ULONG   (STDMETHODCALLTYPE *Release)(ID3D12DXVKInteropDevice1 *);
    HRESULT (STDMETHODCALLTYPE *GetDXGIAdapter)(ID3D12DXVKInteropDevice1 *, REFIID, void **);
    HRESULT (STDMETHODCALLTYPE *GetInstanceExtensions)(ID3D12DXVKInteropDevice1 *, UINT *, const char **);
    HRESULT (STDMETHODCALLTYPE *GetDeviceExtensions)(ID3D12DXVKInteropDevice1 *, UINT *, const char **);
    HRESULT (STDMETHODCALLTYPE *GetDeviceFeatures)(ID3D12DXVKInteropDevice1 *, const void **);
    HRESULT (STDMETHODCALLTYPE *GetVulkanHandles)(ID3D12DXVKInteropDevice1 *, VkInstance *, VkPhysicalDevice *, VkDevice *);
    HRESULT (STDMETHODCALLTYPE *GetVulkanQueueInfo)(ID3D12DXVKInteropDevice1 *, ID3D12CommandQueue *, VkQueue *, UINT32 *);
    void    (STDMETHODCALLTYPE *GetVulkanImageLayout)(ID3D12DXVKInteropDevice1 *, ID3D12Resource *, D3D12_RESOURCE_STATES, VkImageLayout *);
    HRESULT (STDMETHODCALLTYPE *GetVulkanResourceInfo)(ID3D12DXVKInteropDevice1 *, ID3D12Resource *, UINT64 *, UINT64 *);
    HRESULT (STDMETHODCALLTYPE *LockCommandQueue)(ID3D12DXVKInteropDevice1 *, ID3D12CommandQueue *);
    HRESULT (STDMETHODCALLTYPE *UnlockCommandQueue)(ID3D12DXVKInteropDevice1 *, ID3D12CommandQueue *);
    HRESULT (STDMETHODCALLTYPE *GetVulkanResourceInfo1)(ID3D12DXVKInteropDevice1 *, ID3D12Resource *, UINT64 *, UINT64 *, VkFormat *);
    HRESULT (STDMETHODCALLTYPE *CreateInteropCommandQueue)(ID3D12DXVKInteropDevice1 *, const D3D12_COMMAND_QUEUE_DESC *, UINT32, ID3D12CommandQueue **);
    HRESULT (STDMETHODCALLTYPE *CreateInteropCommandAllocator)(ID3D12DXVKInteropDevice1 *, D3D12_COMMAND_LIST_TYPE, UINT32, ID3D12CommandAllocator **);
    HRESULT (STDMETHODCALLTYPE *BeginVkCommandBufferInterop)(ID3D12DXVKInteropDevice1 *, ID3D12CommandList *, VkCommandBuffer *);
    HRESULT (STDMETHODCALLTYPE *EndVkCommandBufferInterop)(ID3D12DXVKInteropDevice1 *, ID3D12CommandList *);
} ID3D12DXVKInteropDevice1Vtbl;

struct ID3D12DXVKInteropDevice1 {
    const ID3D12DXVKInteropDevice1Vtbl *lpVtbl;
};

/* Intel XeSS C ABI types */
typedef int32_t xess_result_t;
#define XESS_RESULT_SUCCESS 0
#define XESS_RESULT_ERROR_INVALID_ARGUMENT (-2)
#define XESS_RESULT_ERROR_INVALID_CONTEXT (-3)
#define XESS_RESULT_ERROR_UNINITIALIZED (-4)
#define XESS_RESULT_ERROR_UNKNOWN (-1000)

typedef struct { uint32_t x; uint32_t y; } xess_2d_t;
typedef struct { uint16_t major; uint16_t minor; uint16_t patch; uint16_t reserved; } xess_version_t;
typedef uint32_t xess_quality_settings_t;

#define XESS_INIT_FLAG_HIGH_RES_MV              (1u << 0)
#define XESS_INIT_FLAG_INVERTED_DEPTH           (1u << 1)
#define XESS_INIT_FLAG_EXPOSURE_SCALE_TEXTURE   (1u << 2)
#define XESS_INIT_FLAG_RESPONSIVE_PIXEL_MASK    (1u << 3)
#define XESS_INIT_FLAG_USE_NDC_VELOCITY         (1u << 4)
#define XESS_INIT_FLAG_EXTERNAL_DESCRIPTOR_HEAP (1u << 5)
#define XESS_INIT_FLAG_LDR_INPUT_COLOR          (1u << 6)
#define XESS_INIT_FLAG_JITTERED_MV              (1u << 7)
#define XESS_INIT_FLAG_ENABLE_AUTOEXPOSURE      (1u << 8)

typedef struct {
    xess_2d_t outputResolution;
    xess_quality_settings_t qualitySetting;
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
    float jitterOffsetX;
    float jitterOffsetY;
    float exposureScale;
    uint32_t resetHistory;
    uint32_t inputWidth;
    uint32_t inputHeight;
    xess_2d_t inputColorBase;
    xess_2d_t inputMotionVectorBase;
    xess_2d_t inputDepthBase;
    xess_2d_t inputResponsiveMaskBase;
    xess_2d_t reservedMask;
    xess_2d_t outputColorBase;
    ID3D12DescriptorHeap *pDescriptorHeap;
    uint32_t descriptorHeapOffset;
} xess_d3d12_execute_params_t;

typedef struct {
    uint64_t bufferHeapSize;
    uint64_t textureHeapSize;
} xess_properties_t;

typedef struct gb_xess_context {
    ID3D12Device *d3d_device;
    ID3D12DXVKInteropDevice1 *interop;
    VkInstance vk_instance;
    VkPhysicalDevice vk_phys;
    VkDevice vk_device;
    PFN_vkCmdInsertDebugUtilsLabelEXT pfn_insert_label;
    xess_d3d12_init_params_t init_params;
    int initialized;
    float jitter_scale_x;
    float jitter_scale_y;
    float velocity_scale_x;
    float velocity_scale_y;
    float exposure_multiplier;
    int logged_exec;
} gb_xess_context;

typedef gb_xess_context *xess_context_handle_t;

/* Official Intel XeSS 1.3 scaling ratios */
static float scale_for_quality(xess_quality_settings_t q) {
    switch (q) {
        case 100: return 3.0f;  /* Ultra Performance */
        case 101: return 2.3f;  /* Performance */
        case 102: return 2.0f;  /* Balanced */
        case 103: return 1.7f;  /* Quality */
        case 104: return 1.5f;  /* Ultra Quality */
        case 105: return 1.3f;  /* Ultra Quality Plus */
        case 106: return 1.0f;  /* Native AA */
        default:  return 2.0f;
    }
}

static uint32_t align2(uint32_t v) { return (v < 2) ? 2 : (v & ~1u); }

__declspec(dllexport) xess_result_t xessGetVersion(xess_version_t *pVersion) {
    if (!pVersion) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
    pVersion->major = 1;
    pVersion->minor = 3;
    pVersion->patch = 1;
    pVersion->reserved = 0;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessGetIntelXeFXVersion(xess_context_handle_t hContext, xess_version_t *pVersion) {
    (void)hContext;
    return xessGetVersion(pVersion);
}

__declspec(dllexport) xess_result_t xessIsOptimalDriver(xess_context_handle_t hContext) {
    (void)hContext;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessGetProperties(xess_context_handle_t hContext, const xess_2d_t *pOutputResolution, xess_properties_t *pBindingProperties) {
    (void)hContext; (void)pOutputResolution;
    if (!pBindingProperties) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
    pBindingProperties->bufferHeapSize = 0;
    pBindingProperties->textureHeapSize = 0;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessGetInputResolution(xess_context_handle_t hContext, const xess_2d_t *pOutputResolution, xess_quality_settings_t qualitySettings, xess_2d_t *pInputResolution) {
    (void)hContext;
    if (!pOutputResolution || !pInputResolution) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
    float s = scale_for_quality(qualitySettings);
    pInputResolution->x = align2((uint32_t)((float)pOutputResolution->x / s + 0.5f));
    pInputResolution->y = align2((uint32_t)((float)pOutputResolution->y / s + 0.5f));
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessGetOptimalInputResolution(
    xess_context_handle_t hContext,
    const xess_2d_t *pOutputResolution,
    xess_quality_settings_t qualitySettings,
    xess_2d_t *pInputResolutionOptimal,
    xess_2d_t *pInputResolutionMin,
    xess_2d_t *pInputResolutionMax)
{
    (void)hContext;
    if (!pOutputResolution || !pInputResolutionOptimal) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
    float s = scale_for_quality(qualitySettings);
    pInputResolutionOptimal->x = align2((uint32_t)((float)pOutputResolution->x / s + 0.5f));
    pInputResolutionOptimal->y = align2((uint32_t)((float)pOutputResolution->y / s + 0.5f));
    if (pInputResolutionMin) {
        pInputResolutionMin->x = align2((uint32_t)((float)pOutputResolution->x / 3.0f + 0.5f));
        pInputResolutionMin->y = align2((uint32_t)((float)pOutputResolution->y / 3.0f + 0.5f));
    }
    if (pInputResolutionMax) {
        pInputResolutionMax->x = pOutputResolution->x;
        pInputResolutionMax->y = pOutputResolution->y;
    }
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessD3D12CreateContext(ID3D12Device *pDevice, xess_context_handle_t *phContext) {
    if (!pDevice || !phContext) return XESS_RESULT_ERROR_INVALID_ARGUMENT;

    ID3D12DXVKInteropDevice1 *interop = NULL;
    HRESULT hr = ID3D12Device_QueryInterface(pDevice, &IID_ID3D12DXVKInteropDevice1, (void **)&interop);
    if (FAILED(hr) || !interop) {
        fprintf(stderr, "[GameBridge libxess] ID3D12DXVKInteropDevice1 QueryInterface failed: 0x%08lx\n", (unsigned long)hr);
        return XESS_RESULT_ERROR_UNKNOWN;
    }

    gb_xess_context *ctx = (gb_xess_context *)calloc(1, sizeof(*ctx));
    if (!ctx) {
        interop->lpVtbl->Release(interop);
        return XESS_RESULT_ERROR_UNKNOWN;
    }

    ctx->d3d_device = pDevice;
    ctx->interop = interop;
    ctx->jitter_scale_x = 1.0f;
    ctx->jitter_scale_y = 1.0f;
    ctx->velocity_scale_x = 1.0f;
    ctx->velocity_scale_y = 1.0f;
    ctx->exposure_multiplier = 1.0f;

    hr = interop->lpVtbl->GetVulkanHandles(interop, &ctx->vk_instance, &ctx->vk_phys, &ctx->vk_device);
    if (FAILED(hr) || !ctx->vk_instance || !ctx->vk_device) {
        fprintf(stderr, "[GameBridge libxess] GetVulkanHandles failed: 0x%08lx\n", (unsigned long)hr);
        interop->lpVtbl->Release(interop);
        free(ctx);
        return XESS_RESULT_ERROR_UNKNOWN;
    }

    HMODULE vk_mod = GetModuleHandleA("winevulkan.dll");
    if (!vk_mod) vk_mod = LoadLibraryA("winevulkan.dll");
    if (vk_mod) {
        PFN_vkGetDeviceProcAddr gda = (PFN_vkGetDeviceProcAddr)GetProcAddress(vk_mod, "vkGetDeviceProcAddr");
        PFN_vkGetInstanceProcAddr gia = (PFN_vkGetInstanceProcAddr)GetProcAddress(vk_mod, "vkGetInstanceProcAddr");
        if (gda) ctx->pfn_insert_label = (PFN_vkCmdInsertDebugUtilsLabelEXT)gda(ctx->vk_device, "vkCmdInsertDebugUtilsLabelEXT");
        if (!ctx->pfn_insert_label && gia) ctx->pfn_insert_label = (PFN_vkCmdInsertDebugUtilsLabelEXT)gia(ctx->vk_instance, "vkCmdInsertDebugUtilsLabelEXT");
    }

    fprintf(stderr, "[GameBridge libxess] Context created (vk_dev=%p insert_label=%p)\n",
            ctx->vk_device, (void *)ctx->pfn_insert_label);
    *phContext = ctx;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessDestroyContext(xess_context_handle_t hContext) {
    if (!hContext) return XESS_RESULT_SUCCESS;
    if (hContext->interop) hContext->interop->lpVtbl->Release(hContext->interop);
    free(hContext);
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessD3D12BuildPipelines(xess_context_handle_t hContext, ID3D12PipelineLibrary *pPipelineLibrary, int blocking, uint32_t initFlags) {
    (void)hContext; (void)pPipelineLibrary; (void)blocking; (void)initFlags;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessGetPipelineBuildStatus(xess_context_handle_t hContext) {
    (void)hContext;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessD3D12Init(xess_context_handle_t hContext, const xess_d3d12_init_params_t *pInitParams) {
    if (!hContext || !pInitParams) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
    hContext->init_params = *pInitParams;
    hContext->initialized = 1;
    fprintf(stderr, "[GameBridge libxess] Init: output=%ux%u quality=%u flags=0x%x\n",
            pInitParams->outputResolution.x, pInitParams->outputResolution.y,
            pInitParams->qualitySetting, pInitParams->initFlags);
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessD3D12GetInitParams(xess_context_handle_t hContext, xess_d3d12_init_params_t *pInitParams) {
    if (!hContext || !pInitParams) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
    *pInitParams = hContext->init_params;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessD3D12Execute(xess_context_handle_t hContext, ID3D12GraphicsCommandList *pCommandList, const xess_d3d12_execute_params_t *pExecParams) {
    if (!hContext || !pCommandList || !pExecParams) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
    if (!hContext->initialized || !hContext->pfn_insert_label) return XESS_RESULT_ERROR_UNINITIALIZED;
    if (!pExecParams->pColorTexture || !pExecParams->pDepthTexture ||
        !pExecParams->pVelocityTexture || !pExecParams->pOutputTexture)
        return XESS_RESULT_ERROR_INVALID_ARGUMENT;

    uint64_t c_h = 0, d_h = 0, m_h = 0, o_h = 0, e_h = 0, rm_h = 0, off = 0;
    ID3D12DXVKInteropDevice1 *interop = hContext->interop;
    if (FAILED(interop->lpVtbl->GetVulkanResourceInfo(interop, pExecParams->pColorTexture, &c_h, &off)) ||
        FAILED(interop->lpVtbl->GetVulkanResourceInfo(interop, pExecParams->pDepthTexture, &d_h, &off)) ||
        FAILED(interop->lpVtbl->GetVulkanResourceInfo(interop, pExecParams->pVelocityTexture, &m_h, &off)) ||
        FAILED(interop->lpVtbl->GetVulkanResourceInfo(interop, pExecParams->pOutputTexture, &o_h, &off))) {
        return XESS_RESULT_ERROR_UNKNOWN;
    }
    uint32_t init_flags = hContext->init_params.initFlags;
    int use_exp_tex = ((init_flags & XESS_INIT_FLAG_EXPOSURE_SCALE_TEXTURE) != 0) &&
                      ((init_flags & XESS_INIT_FLAG_ENABLE_AUTOEXPOSURE) == 0);
    if (use_exp_tex && pExecParams->pExposureScaleTexture) {
        if (FAILED(interop->lpVtbl->GetVulkanResourceInfo(interop, pExecParams->pExposureScaleTexture, &e_h, &off)))
            e_h = 0;
    }
    if (pExecParams->pResponsivePixelMaskTexture) {
        if (FAILED(interop->lpVtbl->GetVulkanResourceInfo(interop, pExecParams->pResponsivePixelMaskTexture, &rm_h, &off)))
            rm_h = 0;
    }

    VkCommandBuffer vk_cmd = NULL;
    if (FAILED(interop->lpVtbl->BeginVkCommandBufferInterop(interop, (ID3D12CommandList *)pCommandList, &vk_cmd)) || !vk_cmd) {
        return XESS_RESULT_ERROR_UNKNOWN;
    }

    uint32_t in_w = pExecParams->inputWidth;
    uint32_t in_h = pExecParams->inputHeight;
    uint32_t out_w = hContext->init_params.outputResolution.x;
    uint32_t out_h = hContext->init_params.outputResolution.y;

    float jx = pExecParams->jitterOffsetX * hContext->jitter_scale_x;
    float jy = pExecParams->jitterOffsetY * hContext->jitter_scale_y;
    float mvx = hContext->velocity_scale_x;
    float mvy = hContext->velocity_scale_y;
    if (init_flags & XESS_INIT_FLAG_USE_NDC_VELOCITY) {
        uint32_t mv_w = (init_flags & XESS_INIT_FLAG_HIGH_RES_MV) ? out_w : in_w;
        uint32_t mv_h = (init_flags & XESS_INIT_FLAG_HIGH_RES_MV) ? out_h : in_h;
        mvx = (float)mv_w * 0.5f * hContext->velocity_scale_x;
        mvy = -(float)mv_h * 0.5f * hContext->velocity_scale_y;
    }
    unsigned int rev = (init_flags & XESS_INIT_FLAG_INVERTED_DEPTH) ? 1u : 0u;
    float pre_exp = (pExecParams->exposureScale > 0.0f ? pExecParams->exposureScale : 1.0f) *
                    (hContext->exposure_multiplier > 0.0f ? hContext->exposure_multiplier : 1.0f);

    char payload[384];
    snprintf(payload, sizeof(payload),
             "__GAMEBRIDGE_METALFX4__:c=%llx,d=%llx,m=%llx,o=%llx,iw=%u,ih=%u,ow=%u,oh=%u,jx=%.6f,jy=%.6f,mvx=%.6f,mvy=%.6f,r=%u,rev=%u,e=%llx,rm=%llx,exp=%.6f,fl=%u",
             (unsigned long long)c_h, (unsigned long long)d_h,
             (unsigned long long)m_h, (unsigned long long)o_h,
             in_w, in_h, out_w, out_h, jx, jy, mvx, mvy,
             pExecParams->resetHistory ? 1u : 0u, rev,
             (unsigned long long)e_h, (unsigned long long)rm_h,
             pre_exp, init_flags);

    VkDebugUtilsLabelEXT lbl;
    lbl.sType = 1000128002u;
    lbl.pNext = NULL;
    lbl.pLabelName = payload;
    lbl.color[0] = lbl.color[1] = lbl.color[2] = lbl.color[3] = 0.0f;

    hContext->pfn_insert_label(vk_cmd, &lbl);
    interop->lpVtbl->EndVkCommandBufferInterop(interop, (ID3D12CommandList *)pCommandList);

    if (!hContext->logged_exec) {
        hContext->logged_exec = 1;
        fprintf(stderr, "[GameBridge libxess] First MetalFX4 execute dispatched: %ux%u -> %ux%u (jx=%.3f jy=%.3f mv=%.1f,%.1f rev=%u exp=%.3f e=%d rm=%d flags=0x%x)\n",
                in_w, in_h, out_w, out_h, jx, jy, mvx, mvy, rev, pre_exp, e_h != 0, rm_h != 0, init_flags);
    }
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessSetJitterScale(xess_context_handle_t hContext, float x, float y) {
    if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
    hContext->jitter_scale_x = x;
    hContext->jitter_scale_y = y;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessGetJitterScale(xess_context_handle_t hContext, float *pX, float *pY) {
    if (!hContext || !pX || !pY) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
    *pX = hContext->jitter_scale_x;
    *pY = hContext->jitter_scale_y;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessSetVelocityScale(xess_context_handle_t hContext, float x, float y) {
    if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
    hContext->velocity_scale_x = x;
    hContext->velocity_scale_y = y;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessGetVelocityScale(xess_context_handle_t hContext, float *pX, float *pY) {
    if (!hContext || !pX || !pY) return XESS_RESULT_ERROR_INVALID_ARGUMENT;
    *pX = hContext->velocity_scale_x;
    *pY = hContext->velocity_scale_y;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessSetExposureMultiplier(xess_context_handle_t hContext, float scale) {
    if (!hContext) return XESS_RESULT_ERROR_INVALID_CONTEXT;
    hContext->exposure_multiplier = scale;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) float xessGetExposureMultiplier(xess_context_handle_t hContext) {
    return hContext ? hContext->exposure_multiplier : 1.0f;
}

__declspec(dllexport) xess_result_t xessSetLoggingCallback(xess_context_handle_t hContext, int level, void *cb) {
    (void)hContext; (void)level; (void)cb;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessForceLegacyScaleFactors(xess_context_handle_t hContext, int force) {
    (void)hContext; (void)force;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessSelectNetworkModel(xess_context_handle_t hContext, uint32_t network) {
    (void)hContext; (void)network;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessStartDump(xess_context_handle_t hContext, const void *pDumpParams) {
    (void)hContext; (void)pDumpParams;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessD3D12GetProfilingData(xess_context_handle_t hContext, void *pProfilingData) {
    (void)hContext; (void)pProfilingData;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessD3D12GetResourcesToDump(xess_context_handle_t hContext, void *pResources) {
    (void)hContext; (void)pResources;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessSetMaxResponsiveMaskValue(xess_context_handle_t hContext, float value) {
    (void)hContext; (void)value;
    return XESS_RESULT_SUCCESS;
}

__declspec(dllexport) xess_result_t xessGetMaxResponsiveMaskValue(xess_context_handle_t hContext, float *pValue) {
    (void)hContext;
    if (pValue) *pValue = 1.0f;
    return XESS_RESULT_SUCCESS;
}
