#define COBJMACROS
#define INITGUID

#include "probe.h"
#include <d3d11.h>

static void report_hex(HRESULT value) {
    static const char digits[] = "0123456789abcdef";
    char text[11];
    unsigned int i;
    text[0] = '0';
    text[1] = 'x';
    for (i = 0; i != 8; ++i) {
        text[9 - i] = digits[((unsigned long)value >> (i * 4)) & 0xf];
    }
    text[10] = '\0';
    report(text);
}

static void fail_stage(DWORD code, const char *stage, HRESULT hr) {
    report("GAMEBRIDGE_D3D11_VALIDATION_FAILED_");
    report(stage);
    report("=");
    report_hex(hr);
    report("\n");
    ExitProcess(code);
}

static void fail_condition(DWORD code, const char *stage) {
    fail_stage(code, stage, E_FAIL);
}

static void require_succeeded(HRESULT hr, DWORD code, const char *stage) {
    if (FAILED(hr)) fail_stage(code, stage, hr);
}

static void require_rejected(HRESULT hr, void *output, DWORD code, const char *stage) {
    if (SUCCEEDED(hr) || output != NULL) fail_stage(code, stage, hr);
}

static void require_condition(int condition, DWORD code, const char *stage) {
    if (!condition) fail_condition(code, stage);
}

static void expect_create_device_failure(PFN_D3D11_CREATE_DEVICE create_device,
                                         D3D_DRIVER_TYPE driver_type, UINT flags,
                                         DWORD code, const char *stage) {
    ID3D11Device *device = (ID3D11Device *)(ULONG_PTR)1;
    ID3D11DeviceContext *context = (ID3D11DeviceContext *)(ULONG_PTR)1;
    D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0;
    HRESULT hr = create_device(NULL, driver_type, NULL, flags, &level, 1,
                               D3D11_SDK_VERSION, &device, NULL, &context);
    if (SUCCEEDED(hr) || device != NULL || context != NULL) {
        fail_stage(code, stage, hr);
    }
}

static D3D11_TEXTURE2D_DESC texture_desc(UINT width, UINT height,
                                           DXGI_FORMAT format, UINT sample_count,
                                           UINT bind_flags) {
    D3D11_TEXTURE2D_DESC desc;
    desc.Width = width;
    desc.Height = height;
    desc.MipLevels = 1;
    desc.ArraySize = 1;
    desc.Format = format;
    desc.SampleDesc.Count = sample_count;
    desc.SampleDesc.Quality = 0;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = bind_flags;
    desc.CPUAccessFlags = 0;
    desc.MiscFlags = 0;
    return desc;
}

void entry(void) {
    HMODULE d3d11;
    PFN_D3D11_CREATE_DEVICE create_device;
    D3D_FEATURE_LEVEL requested_level = D3D_FEATURE_LEVEL_11_0;
    D3D_FEATURE_LEVEL actual_level = 0;
    ID3D11Device *device = NULL;
    ID3D11DeviceContext *context = NULL;
    ID3D11Device *device2 = NULL;
    ID3D11DeviceContext *context2 = NULL;
    ID3D11Texture2D *target = NULL;
    ID3D11Texture2D *target_from_view = NULL;
    ID3D11Texture2D *staging = NULL;
    ID3D11RenderTargetView *view = NULL;
    ID3D11RenderTargetView *cross_view = NULL;
    ID3D11Resource *view_resource = NULL;
    ID3D11Device *child_device = NULL;
    ID3D11Device *view_device = NULL;
    ID3D11Device *qi_device = NULL;
    void *unknown = (void *)(ULONG_PTR)1;
    D3D11_TEXTURE2D_DESC target_desc;
    D3D11_TEXTURE2D_DESC returned_desc;
    D3D11_TEXTURE2D_DESC staging_desc;
    D3D11_MAPPED_SUBRESOURCE mapped;
    D3D11_MAPPED_SUBRESOURCE duplicate_map;
    D3D11_SUBRESOURCE_DATA initial_data;
    DWORD initial_pixels[16];
    float clear_color[4] = {1.0f, 0.0f, 0.0f, 1.0f};
    unsigned char *pixels;
    UINT row;
    UINT column;
    HRESULT hr;
    static const IID unknown_iid = {
        0x01234567, 0x89ab, 0x4cde, {0x80, 0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd}
    };

    d3d11 = LoadLibraryA("d3d11.dll");
    if (!d3d11) fail_stage(100, "LOAD_LIBRARY", HRESULT_FROM_WIN32(GetLastError()));
    create_device = (PFN_D3D11_CREATE_DEVICE)GetProcAddress(d3d11, "D3D11CreateDevice");
    if (!create_device) fail_stage(101, "CREATE_DEVICE_EXPORT", E_NOINTERFACE);

    /* The bridge deliberately exposes only a hardware, flags-zero, 11_0 path. */
    expect_create_device_failure(create_device, D3D_DRIVER_TYPE_WARP, 0, 102,
                                 "REJECT_DRIVER");
    expect_create_device_failure(create_device, D3D_DRIVER_TYPE_HARDWARE,
                                 D3D11_CREATE_DEVICE_DEBUG, 103, "REJECT_FLAGS");

    hr = create_device(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, &requested_level, 1,
                       D3D11_SDK_VERSION, &device, &actual_level, &context);
    require_succeeded(hr, 104, "CREATE_DEVICE");
    require_condition(actual_level == D3D_FEATURE_LEVEL_11_0, 105, "FEATURE_LEVEL");
    require_condition(device != NULL && context != NULL, 106, "DEVICE_CONTEXT_OUTPUT");

    hr = ID3D11Device_QueryInterface(device, &unknown_iid, &unknown);
    require_rejected(hr, unknown, 107, "QI_UNKNOWN");

    hr = ID3D11Device_QueryInterface(device, &IID_ID3D11Device, (void **)&qi_device);
    require_succeeded(hr, 108, "QI_DEVICE");
    require_condition(qi_device != NULL, 109, "QI_DEVICE_OUTPUT");
    ID3D11Device_Release(qi_device);
    qi_device = NULL;
    ID3D11Device_AddRef(device);
    ID3D11Device_Release(device);

    ID3D11DeviceContext_GetDevice(context, &child_device);
    require_condition(child_device == device, 110, "CONTEXT_GET_DEVICE");
    ID3D11Device_Release(child_device);
    child_device = NULL;

    /* Unsupported texture inputs must fail and must clear the output pointer. */
    target_desc = texture_desc(4, 4, DXGI_FORMAT_B8G8R8A8_UNORM, 1,
                               D3D11_BIND_RENDER_TARGET);
    target = (ID3D11Texture2D *)(ULONG_PTR)1;
    hr = ID3D11Device_CreateTexture2D(device, &target_desc, NULL, &target);
    require_rejected(hr, target, 111, "REJECT_FORMAT");
    target = NULL;

    target_desc = texture_desc(4, 4, DXGI_FORMAT_R8G8B8A8_UNORM, 2,
                               D3D11_BIND_RENDER_TARGET);
    target = (ID3D11Texture2D *)(ULONG_PTR)1;
    hr = ID3D11Device_CreateTexture2D(device, &target_desc, NULL, &target);
    require_rejected(hr, target, 112, "REJECT_MSAA");
    target = NULL;

    target_desc = texture_desc(4, 4, DXGI_FORMAT_R8G8B8A8_UNORM, 1,
                               D3D11_BIND_RENDER_TARGET);
    for (row = 0; row != 16; ++row) initial_pixels[row] = 0;
    initial_data.pSysMem = initial_pixels;
    initial_data.SysMemPitch = 16;
    initial_data.SysMemSlicePitch = 64;
    target = (ID3D11Texture2D *)(ULONG_PTR)1;
    hr = ID3D11Device_CreateTexture2D(device, &target_desc, &initial_data, &target);
    require_rejected(hr, target, 113, "REJECT_INITIAL_DATA");
    target = NULL;

    target_desc = texture_desc(1025, 1, DXGI_FORMAT_R8G8B8A8_UNORM, 1,
                               D3D11_BIND_RENDER_TARGET);
    target = (ID3D11Texture2D *)(ULONG_PTR)1;
    hr = ID3D11Device_CreateTexture2D(device, &target_desc, NULL, &target);
    require_rejected(hr, target, 114, "REJECT_SIZE");
    target = NULL;

    target_desc = texture_desc(4, 4, DXGI_FORMAT_R8G8B8A8_UNORM, 1,
                               D3D11_BIND_RENDER_TARGET);
    hr = ID3D11Device_CreateTexture2D(device, &target_desc, NULL, &target);
    require_succeeded(hr, 115, "CREATE_TARGET");
    require_condition(target != NULL, 116, "TARGET_OUTPUT");

    /* Null RTV desc is the supported default view. */
    hr = ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)target, NULL, &view);
    require_succeeded(hr, 117, "CREATE_RTV");
    require_condition(view != NULL, 118, "RTV_OUTPUT");

    ID3D11DeviceChild_GetDevice((ID3D11DeviceChild *)view, &view_device);
    require_condition(view_device == device, 119, "RTV_GET_DEVICE");
    ID3D11Device_Release(view_device);
    view_device = NULL;

    /* Release the caller's texture reference; the RTV must retain the resource. */
    ID3D11Texture2D_Release(target);
    target = NULL;
    ID3D11RenderTargetView_GetResource(view, &view_resource);
    require_condition(view_resource != NULL, 120, "RTV_GET_RESOURCE");
    hr = ID3D11Resource_QueryInterface(view_resource, &IID_ID3D11Texture2D,
                                       (void **)&target_from_view);
    require_succeeded(hr, 121, "RESOURCE_QI_TEXTURE");
    ID3D11Resource_Release(view_resource);
    view_resource = NULL;
    require_condition(target_from_view != NULL, 122, "RESOURCE_QI_OUTPUT");

    ID3D11Texture2D_GetDesc(target_from_view, &returned_desc);
    require_condition(returned_desc.Width == target_desc.Width &&
                      returned_desc.Height == target_desc.Height &&
                      returned_desc.MipLevels == 1 && returned_desc.ArraySize == 1 &&
                      returned_desc.Format == DXGI_FORMAT_R8G8B8A8_UNORM &&
                      returned_desc.SampleDesc.Count == 1 &&
                      returned_desc.BindFlags == D3D11_BIND_RENDER_TARGET,
                      123, "TARGET_DESC");

    staging_desc = texture_desc(4, 4, DXGI_FORMAT_R8G8B8A8_UNORM, 1, 0);
    staging_desc.Usage = D3D11_USAGE_STAGING;
    staging_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    hr = ID3D11Device_CreateTexture2D(device, &staging_desc, NULL, &staging);
    require_succeeded(hr, 124, "CREATE_STAGING");
    require_condition(staging != NULL, 125, "STAGING_OUTPUT");

    /* A resource from device one cannot be used to create a view on device two. */
    hr = create_device(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, &requested_level, 1,
                       D3D11_SDK_VERSION, &device2, &actual_level, &context2);
    require_succeeded(hr, 126, "CREATE_SECOND_DEVICE");
    cross_view = (ID3D11RenderTargetView *)(ULONG_PTR)1;
    hr = ID3D11Device_CreateRenderTargetView(device2,
                                             (ID3D11Resource *)target_from_view,
                                             NULL, &cross_view);
    require_rejected(hr, cross_view, 127, "REJECT_CROSS_DEVICE");
    cross_view = NULL;
    ID3D11DeviceContext_Release(context2);
    context2 = NULL;
    ID3D11Device_Release(device2);
    device2 = NULL;

    /* Children must keep the device alive after the caller releases it. */
    ID3D11Device_Release(device);
    device = NULL;
    ID3D11DeviceContext_GetDevice(context, &child_device);
    require_condition(child_device != NULL, 134, "DEVICE_RETAINED_BY_CHILD");
    ID3D11Device_Release(child_device);
    child_device = NULL;

    ID3D11DeviceContext_ClearRenderTargetView(context, view, clear_color);
    ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)staging,
                                     (ID3D11Resource *)target_from_view);

    mapped.pData = NULL;
    mapped.RowPitch = 0;
    mapped.DepthPitch = 0;
    hr = ID3D11DeviceContext_Map(context, (ID3D11Resource *)staging, 0,
                                 D3D11_MAP_READ, 0, &mapped);
    require_succeeded(hr, 128, "MAP_READ");
    require_condition(mapped.pData != NULL && mapped.RowPitch >= 16, 129,
                      "MAP_READ_OUTPUT");
    duplicate_map.pData = NULL;
    duplicate_map.RowPitch = 0;
    duplicate_map.DepthPitch = 0;
    hr = ID3D11DeviceContext_Map(context, (ID3D11Resource *)staging, 0,
                                 D3D11_MAP_READ, 0, &duplicate_map);
    require_rejected(hr, duplicate_map.pData, 130, "REJECT_DUPLICATE_MAP");
    pixels = (unsigned char *)mapped.pData;
    for (row = 0; row != 4; ++row) {
        for (column = 0; column != 4; ++column) {
            unsigned char *pixel = pixels + row * mapped.RowPitch + column * 4;
            require_condition(pixel[0] == 255 && pixel[1] == 0 && pixel[2] == 0 &&
                              pixel[3] == 255, 131, "CLEAR_COPY_PIXELS");
        }
    }
    ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)staging, 0);

    mapped.pData = NULL;
    mapped.RowPitch = 0;
    mapped.DepthPitch = 0;
    hr = ID3D11DeviceContext_Map(context, (ID3D11Resource *)staging, 0,
                                 D3D11_MAP_READ, 0, &mapped);
    require_succeeded(hr, 132, "REMAP_READ");
    require_condition(mapped.pData != NULL && mapped.RowPitch >= 16, 133,
                      "REMAP_READ_OUTPUT");
    ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)staging, 0);

    ID3D11Texture2D_Release(staging);
    staging = NULL;
    ID3D11Texture2D_Release(target_from_view);
    target_from_view = NULL;
    ID3D11RenderTargetView_Release(view);
    view = NULL;
    ID3D11DeviceContext_Release(context);
    context = NULL;
    FreeLibrary(d3d11);

    report("GAMEBRIDGE_D3D11_VALIDATION_OK\n");
    ExitProcess(0);
}
