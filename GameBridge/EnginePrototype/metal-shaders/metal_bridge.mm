#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dispatch/dispatch.h>

#include "metal_bridge.h"
#include "airconv_public.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <new>
#include <string>
#include <vector>

static const size_t kMaxDxbcBytes = 64u * 1024u * 1024u;
static const uint32_t kMaxDimension = 1024;
static const size_t kMaxAttributes = 16;
static const uint32_t kMaxTimeoutMs = 10000;

template <typename Fn> static auto with_autorelease_pool(Fn &&function) -> decltype(function());

static void set_error(char *buffer, size_t capacity, const char *message)
{
    if (!buffer || !capacity)
        return;
    size_t length = strlen(message);
    if (length >= capacity)
        length = capacity - 1;
    memcpy(buffer, message, length);
    buffer[length] = '\0';
}

static void set_error_ns(char *buffer, size_t capacity, NSString *message)
{
    set_error(buffer, capacity, message ? message.UTF8String : "unknown Metal error");
}

static std::string airconv_error(sm50_error_t error)
{
    if (!error)
        return "DXMT airconv returned an unspecified error";
    char text[1024];
    size_t size = SM50GetErrorMessage(error, text, sizeof(text));
    SM50FreeError(error);
    return std::string(text, size);
}

static id<MTLLibrary> load_library(id<MTLDevice> device, const void *dxbc, size_t dxbc_size,
        char *error_buffer, size_t error_capacity)
{
    sm50_shader_t shader = nullptr;
    sm50_error_t error = nullptr;
    MTL_SHADER_REFLECTION reflection = {};
    if (!dxbc || !dxbc_size || dxbc_size > kMaxDxbcBytes)
    {
        set_error(error_buffer, error_capacity, "DXBC input is empty or exceeds the 64 MiB bound");
        return nil;
    }
    if (SM50Initialize(dxbc, dxbc_size, &shader, &reflection, &error))
    {
        std::string text = airconv_error(error);
        set_error(error_buffer, error_capacity, text.c_str());
        return nil;
    }

    SM50_SHADER_COMMON_DATA common = {};
    common.next = nullptr;
    common.type = SM50_SHADER_COMMON;
    common.metal_version = SM50_SHADER_METAL_320;
    common.flags = (SM50_SHADER_FLAG)0;
    sm50_bitcode_t bitcode = nullptr;
    error = nullptr;
    if (SM50Compile(shader, (SM50_SHADER_COMPILATION_ARGUMENT_DATA *)&common,
            "shader_main", &bitcode, &error))
    {
        std::string text = airconv_error(error);
        SM50Destroy(shader);
        set_error(error_buffer, error_capacity, text.c_str());
        return nil;
    }

    SM50_COMPILED_BITCODE compiled = {};
    SM50GetCompiledBitcode(bitcode, &compiled);
    NSData *data = [NSData dataWithBytes:compiled.Data length:(NSUInteger)compiled.Size];
    SM50DestroyBitcode(bitcode);
    SM50Destroy(shader);
    if (!data || !data.length)
    {
        set_error(error_buffer, error_capacity, "DXMT airconv produced an empty Metal library");
        return nil;
    }

    dispatch_data_t dispatch_data = dispatch_data_create(data.bytes, data.length,
            dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    if (!dispatch_data)
    {
        set_error(error_buffer, error_capacity, "allocating Metal library data failed");
        return nil;
    }
    NSError *metal_error = nil;
    id<MTLLibrary> library = [device newLibraryWithData:dispatch_data error:&metal_error];
    if (!library)
        set_error_ns(error_buffer, error_capacity, metal_error.localizedDescription);
    return library;
}

struct BridgePipeline {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLRenderPipelineState> pipeline;
    NSString *adapter_name;
    uint32_t width;
    uint32_t height;
    uint32_t stride;
};

struct BridgeDrawPipeline;
static void destroy_draw_pipeline(BridgeDrawPipeline *pipeline);

struct gb_metal_pipeline {
    BridgePipeline *impl;
    BridgeDrawPipeline *draw_impl;
    NSString *draw_adapter_name;
};

extern "C" int gb_metal_pipeline_create(const void *vertex_dxbc, size_t vertex_size,
        const void *pixel_dxbc, size_t pixel_size,
        const struct gb_metal_vertex_layout *layout,
        uint32_t width, uint32_t height,
        struct gb_metal_pipeline **out_pipeline,
        char *error_buffer, size_t error_capacity)
{
    return with_autorelease_pool([&]() -> int {
    if (out_pipeline)
        *out_pipeline = nullptr;
    if (!out_pipeline || !layout || !layout->attributes || !layout->attribute_count ||
        layout->attribute_count > kMaxAttributes || !layout->stride ||
        !width || !height || width > kMaxDimension || height > kMaxDimension)
    {
        set_error(error_buffer, error_capacity, "invalid pipeline dimensions or vertex layout");
        return GB_METAL_INVALID_ARGUMENT;
    }

    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device)
    {
        set_error(error_buffer, error_capacity, "native Metal device unavailable");
        return GB_METAL_DEVICE_ERROR;
    }
    id<MTLCommandQueue> queue = [device newCommandQueue];
    if (!queue)
    {
        set_error(error_buffer, error_capacity, "creating Metal command queue failed");
        return GB_METAL_DEVICE_ERROR;
    }

    id<MTLLibrary> vertex_library = load_library(device, vertex_dxbc, vertex_size,
            error_buffer, error_capacity);
    if (!vertex_library)
        return GB_METAL_TRANSLATION_ERROR;
    id<MTLLibrary> pixel_library = load_library(device, pixel_dxbc, pixel_size,
            error_buffer, error_capacity);
    if (!pixel_library)
        return GB_METAL_TRANSLATION_ERROR;
    id<MTLFunction> vertex_function = [vertex_library newFunctionWithName:@"shader_main"];
    id<MTLFunction> pixel_function = [pixel_library newFunctionWithName:@"shader_main"];
    if (!vertex_function || !pixel_function)
    {
        set_error(error_buffer, error_capacity, "DXMT Metal library has no shader_main function");
        return GB_METAL_TRANSLATION_ERROR;
    }

    MTLVertexDescriptor *vertex_descriptor = [[MTLVertexDescriptor alloc] init];
    for (size_t i = 0; i < layout->attribute_count; ++i)
    {
        const struct gb_metal_vertex_attribute &attribute = layout->attributes[i];
        if (attribute.buffer_index != 0 || attribute.offset >= layout->stride)
        {
            set_error(error_buffer, error_capacity, "vertex attribute must use buffer 0 and fit the layout stride");
            return GB_METAL_INVALID_ARGUMENT;
        }
        if (attribute.format < GB_METAL_VERTEX_FLOAT || attribute.format > GB_METAL_VERTEX_FLOAT4)
        {
            set_error(error_buffer, error_capacity, "unsupported vertex attribute format");
            return GB_METAL_INVALID_ARGUMENT;
        }
        vertex_descriptor.attributes[i].format = (MTLVertexFormat)attribute.format;
        vertex_descriptor.attributes[i].offset = attribute.offset;
        vertex_descriptor.attributes[i].bufferIndex = attribute.buffer_index;
    }
    vertex_descriptor.layouts[0].stride = layout->stride;
    vertex_descriptor.layouts[0].stepFunction = MTLVertexStepFunctionPerVertex;
    MTLRenderPipelineDescriptor *descriptor = [[MTLRenderPipelineDescriptor alloc] init];
    descriptor.vertexFunction = vertex_function;
    descriptor.fragmentFunction = pixel_function;
    descriptor.vertexDescriptor = vertex_descriptor;
    descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    NSError *metal_error = nil;
    id<MTLRenderPipelineState> pipeline = [device newRenderPipelineStateWithDescriptor:descriptor error:&metal_error];
    if (!pipeline)
    {
        set_error_ns(error_buffer, error_capacity, metal_error.localizedDescription);
        return GB_METAL_DEVICE_ERROR;
    }

    BridgePipeline *impl = new (std::nothrow) BridgePipeline{};
    gb_metal_pipeline *result = new (std::nothrow) gb_metal_pipeline{};
    if (!impl || !result)
    {
        delete impl;
        delete result;
        set_error(error_buffer, error_capacity, "allocating Metal pipeline wrapper failed");
        return GB_METAL_OUT_OF_MEMORY;
    }
    impl->device = device;
    impl->queue = queue;
    impl->pipeline = pipeline;
    impl->adapter_name = device.name;
    impl->width = width;
    impl->height = height;
    impl->stride = layout->stride;
    result->impl = impl;
    result->draw_impl = nullptr;
    result->draw_adapter_name = nil;
    *out_pipeline = result;
    return GB_METAL_OK;

    });}

extern "C" void gb_metal_pipeline_destroy(struct gb_metal_pipeline *pipeline)
{
    if (!pipeline)
        return;
    destroy_draw_pipeline(pipeline->draw_impl);
    delete pipeline->impl;
    delete pipeline;
}

extern "C" const char *gb_metal_pipeline_adapter_name(const struct gb_metal_pipeline *pipeline)
{
    if (!pipeline)
        return nullptr;
    if (pipeline->impl)
        return pipeline->impl->adapter_name.UTF8String;
    return pipeline->draw_adapter_name.UTF8String;
}

extern "C" int gb_metal_pipeline_draw(struct gb_metal_pipeline *pipeline,
        const void *vertex_data, size_t vertex_bytes,
        uint32_t vertex_count,
        uint8_t *output_rgba, size_t output_capacity,
        uint32_t timeout_ms,
        char *error_buffer, size_t error_capacity)
{
    return with_autorelease_pool([&]() -> int {
    if (!pipeline || !pipeline->impl || !vertex_data || !vertex_count || !output_rgba ||
        vertex_count > 1u << 20 || vertex_bytes > 64u * 1024u * 1024u ||
        vertex_bytes < (size_t)vertex_count * pipeline->impl->stride ||
        output_capacity < (size_t)pipeline->impl->width * pipeline->impl->height * 4u)
    {
        set_error(error_buffer, error_capacity, "invalid draw buffer or output capacity");
        return GB_METAL_INVALID_ARGUMENT;
    }
    if (!timeout_ms || timeout_ms > kMaxTimeoutMs)
        timeout_ms = 2000;

    const NSUInteger width = pipeline->impl->width;
    const NSUInteger height = pipeline->impl->height;
    const NSUInteger row_bytes = width * 4;
    MTLTextureDescriptor *texture_descriptor =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                            width:width height:height mipmapped:NO];
    texture_descriptor.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> texture = [pipeline->impl->device newTextureWithDescriptor:texture_descriptor];
    id<MTLBuffer> vertices = [pipeline->impl->device newBufferWithBytes:vertex_data length:vertex_bytes
                                                                  options:MTLResourceStorageModeShared];
    id<MTLBuffer> readback = [pipeline->impl->device newBufferWithLength:row_bytes * height
                                                                    options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> command_buffer = [pipeline->impl->queue commandBuffer];
    if (!texture || !vertices || !readback || !command_buffer)
    {
        set_error(error_buffer, error_capacity, "allocating Metal draw resources failed");
        return GB_METAL_OUT_OF_MEMORY;
    }

    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 1.0);
    id<MTLRenderCommandEncoder> encoder = [command_buffer renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:pipeline->impl->pipeline];
    [encoder setVertexBuffer:vertices offset:0 atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:vertex_count];
    [encoder endEncoding];
    id<MTLBlitCommandEncoder> blit = [command_buffer blitCommandEncoder];
    [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(width, height, 1) toBuffer:readback destinationOffset:0
        destinationBytesPerRow:row_bytes destinationBytesPerImage:row_bytes * height];
    [blit endEncoding];

    dispatch_semaphore_t completion = dispatch_semaphore_create(0);
    [command_buffer addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        dispatch_semaphore_signal(completion);
    }];
    [command_buffer commit];
    dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW, (int64_t)timeout_ms * NSEC_PER_MSEC);
    if (dispatch_semaphore_wait(completion, deadline) != 0)
    {
        /* Metal has no portable command-buffer cancellation API. The completion
         * handler remains owned by the command buffer while it drains. */
        set_error(error_buffer, error_capacity, "Metal draw exceeded bounded completion timeout");
        return GB_METAL_TIMEOUT;
    }
    if (command_buffer.status != MTLCommandBufferStatusCompleted)
    {
        set_error_ns(error_buffer, error_capacity, command_buffer.error.localizedDescription);
        return GB_METAL_DEVICE_ERROR;
    }
    memcpy(output_rgba, readback.contents, row_bytes * height);
    return GB_METAL_OK;

    });}

/*
 * Persistent WIE backend.  The original pipeline API above remains as a
 * standalone proof and intentionally allocates its test resources per draw.
 * This API owns Metal resources across guest calls so D3D11 Draw does not
 * cross the CPU or allocator boundary for every submission.
 */
struct gb_metal_context {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    NSString *adapter_name;
};

struct gb_metal_texture {
    gb_metal_context *context;
    id<MTLTexture> texture;
    uint32_t width;
    uint32_t height;
    uint32_t refs;
};

struct gb_metal_buffer {
    gb_metal_context *context;
    id<MTLBuffer> buffer;
    size_t size;
    uint32_t refs;
};

struct gb_metal_shader {
    gb_metal_context *context;
    std::vector<uint8_t> dxbc;
    gb_metal_shader_stage stage;
    uint32_t refs;
};

struct gb_metal_input_layout {
    gb_metal_context *context;
    std::vector<gb_metal_input_element> elements;
    uint32_t stride;
    uint32_t refs;
};

struct BridgeDrawPipeline {
    gb_metal_context *context;
    id<MTLRenderPipelineState> pipeline;
    NSString *adapter_name;
    uint32_t stride;
    uint32_t refs;
};

static void destroy_draw_pipeline(BridgeDrawPipeline *pipeline)
{
    delete pipeline;
}

static int validate_context(gb_metal_context *context, char *error_buffer, size_t error_capacity)
{
    if (!context || !context->device || !context->queue) {
        set_error(error_buffer, error_capacity, "native Metal context is unavailable");
        return GB_METAL_INVALID_ARGUMENT;
    }
    return GB_METAL_OK;
}


template <typename Fn> static auto with_autorelease_pool(Fn &&function) -> decltype(function())
{
    @autoreleasepool {
        return function();
    }
}

static uint32_t bounded_timeout(uint32_t timeout_ms)
{
    return timeout_ms && timeout_ms <= kMaxTimeoutMs ? timeout_ms : 2000;
}

static int wait_command(id<MTLCommandBuffer> command, uint32_t timeout_ms,
        char *error_buffer, size_t error_capacity)
{
    if (!command) {
        set_error(error_buffer, error_capacity, "creating Metal command buffer failed");
        return GB_METAL_DEVICE_ERROR;
    }
    dispatch_semaphore_t completion = dispatch_semaphore_create(0);
    if (!completion) {
        set_error(error_buffer, error_capacity, "creating Metal completion semaphore failed");
        return GB_METAL_OUT_OF_MEMORY;
    }
    [command addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        (void)completed;
        dispatch_semaphore_signal(completion);
    }];
    [command commit];
    dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)bounded_timeout(timeout_ms) * NSEC_PER_MSEC);
    if (dispatch_semaphore_wait(completion, deadline) != 0) {
        set_error(error_buffer, error_capacity,
                "Metal command exceeded bounded completion timeout");
        return GB_METAL_TIMEOUT;
    }
    if (command.status != MTLCommandBufferStatusCompleted) {
        set_error_ns(error_buffer, error_capacity,
                command.error.localizedDescription ?: @"Metal command failed");
        return GB_METAL_DEVICE_ERROR;
    }
    return GB_METAL_OK;
}

struct Sm50ShaderGuard {
    sm50_shader_t value = nullptr;
    ~Sm50ShaderGuard() { if (value) SM50Destroy(value); }
};

struct Sm50BitcodeGuard {
    sm50_bitcode_t value = nullptr;
    ~Sm50BitcodeGuard() { if (value) SM50DestroyBitcode(value); }
};

struct Sm50ErrorGuard {
    sm50_error_t value = nullptr;
    ~Sm50ErrorGuard() { if (value) SM50FreeError(value); }
};

static id<MTLLibrary> load_library_with_layout(id<MTLDevice> device,
        const void *dxbc, size_t dxbc_size,
        const gb_metal_input_layout *layout,
        char *error_buffer, size_t error_capacity)
{
    Sm50ShaderGuard shader_guard;
    Sm50ErrorGuard error_guard;
    MTL_SHADER_REFLECTION reflection = {};
    if (!dxbc || !dxbc_size || dxbc_size > kMaxDxbcBytes) {
        set_error(error_buffer, error_capacity, "DXBC input is empty or exceeds the 64 MiB bound");
        return nil;
    }
    if (SM50Initialize(dxbc, dxbc_size, &shader_guard.value, &reflection, &error_guard.value)) {
        std::string text = airconv_error(error_guard.value);
        error_guard.value = nullptr;
        set_error(error_buffer, error_capacity, text.c_str());
        return nil;
    }

    SM50_SHADER_COMMON_DATA common = {};
    common.next = nullptr;
    common.type = SM50_SHADER_COMMON;
    common.metal_version = SM50_SHADER_METAL_320;
    common.flags = (SM50_SHADER_FLAG)0;
    std::vector<SM50_IA_INPUT_ELEMENT> ia_elements;
    SM50_SHADER_IA_INPUT_LAYOUT_DATA ia = {};
    SM50_SHADER_COMPILATION_ARGUMENT_DATA *args =
            (SM50_SHADER_COMPILATION_ARGUMENT_DATA *)&common;
    if (layout) {
        ia_elements.reserve(layout->elements.size());
        for (const gb_metal_input_element &element : layout->elements) {
            SM50_IA_INPUT_ELEMENT converted = {};
            converted.reg = element.register_index;
            converted.slot = element.buffer_index;
            converted.aligned_byte_offset = element.offset;
            converted.format = element.format;
            converted.step_function = element.step_function ? 1 : 0;
            converted.step_rate = element.step_rate;
            ia_elements.push_back(converted);
        }
        ia.next = &common;
        ia.type = SM50_SHADER_IA_INPUT_LAYOUT;
        ia.index_buffer_format = SM50_INDEX_BUFFER_FORMAT_NONE;
        ia.slot_mask = 0;
        for (const SM50_IA_INPUT_ELEMENT &element : ia_elements)
            ia.slot_mask |= 1u << element.slot;
        ia.num_elements = (uint32_t)ia_elements.size();
        ia.elements = ia_elements.data();
        args = (SM50_SHADER_COMPILATION_ARGUMENT_DATA *)&ia;
    }

    Sm50BitcodeGuard bitcode_guard;
    error_guard.value = nullptr;
    if (SM50Compile(shader_guard.value, args, "shader_main", &bitcode_guard.value, &error_guard.value)) {
        std::string text = airconv_error(error_guard.value);
        error_guard.value = nullptr;
        set_error(error_buffer, error_capacity, text.c_str());
        return nil;
    }
    SM50_COMPILED_BITCODE compiled = {};
    SM50GetCompiledBitcode(bitcode_guard.value, &compiled);
    NSData *data = [NSData dataWithBytes:compiled.Data length:(NSUInteger)compiled.Size];
    SM50DestroyBitcode(bitcode_guard.value);
    bitcode_guard.value = nullptr;
    SM50Destroy(shader_guard.value);
    shader_guard.value = nullptr;
    if (!data || !data.length) {
        set_error(error_buffer, error_capacity, "DXMT airconv produced an empty Metal library");
        return nil;
    }
    dispatch_data_t dispatch_data = dispatch_data_create(data.bytes, data.length,
            dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    if (!dispatch_data) {
        set_error(error_buffer, error_capacity, "allocating Metal library data failed");
        return nil;
    }
    NSError *metal_error = nil;
    id<MTLLibrary> library = [device newLibraryWithData:dispatch_data error:&metal_error];
    if (!library)
        set_error_ns(error_buffer, error_capacity, metal_error.localizedDescription);
    return library;
}

extern "C" int gb_metal_context_create(struct gb_metal_context **out_context,
        char *error_buffer, size_t error_capacity)
{
    return with_autorelease_pool([&]() -> int {
    if (out_context)
        *out_context = nullptr;
    if (!out_context) {
        set_error(error_buffer, error_capacity, "context output pointer is null");
        return GB_METAL_INVALID_ARGUMENT;
    }
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) {
        set_error(error_buffer, error_capacity, "native Metal device unavailable");
        return GB_METAL_DEVICE_ERROR;
    }
    id<MTLCommandQueue> queue = [device newCommandQueue];
    if (!queue) {
        set_error(error_buffer, error_capacity, "creating Metal command queue failed");
        return GB_METAL_DEVICE_ERROR;
    }
    gb_metal_context *context = new (std::nothrow) gb_metal_context{};
    if (!context) {
        set_error(error_buffer, error_capacity, "allocating Metal context failed");
        return GB_METAL_OUT_OF_MEMORY;
    }
    context->device = device;
    context->queue = queue;
    context->adapter_name = device.name;
    *out_context = context;
    return GB_METAL_OK;

    });}

extern "C" void gb_metal_context_destroy(struct gb_metal_context *context)
{
    delete context;
}

extern "C" const char *gb_metal_context_adapter_name(const struct gb_metal_context *context)
{
    return context ? context->adapter_name.UTF8String : nullptr;
}

extern "C" int gb_metal_texture_create(struct gb_metal_context *context,
        uint32_t width, uint32_t height, struct gb_metal_texture **out_texture,
        char *error_buffer, size_t error_capacity)
{
    return with_autorelease_pool([&]() -> int {
    if (out_texture)
        *out_texture = nullptr;
    if (validate_context(context, error_buffer, error_capacity) != GB_METAL_OK ||
        !out_texture || !width || !height || width > kMaxDimension || height > kMaxDimension) {
        set_error(error_buffer, error_capacity, "invalid Metal texture dimensions or context");
        return GB_METAL_INVALID_ARGUMENT;
    }
    MTLTextureDescriptor *descriptor =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                width:width height:height mipmapped:NO];
    descriptor.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead |
            MTLTextureUsageShaderWrite;
    id<MTLTexture> texture = [context->device newTextureWithDescriptor:descriptor];
    if (!texture) {
        set_error(error_buffer, error_capacity, "allocating Metal texture failed");
        return GB_METAL_OUT_OF_MEMORY;
    }
    gb_metal_texture *result = new (std::nothrow) gb_metal_texture{};
    if (!result) {
        set_error(error_buffer, error_capacity, "allocating Metal texture wrapper failed");
        return GB_METAL_OUT_OF_MEMORY;
    }
    result->context = context;
    result->texture = texture;
    result->width = width;
    result->height = height;
    result->refs = 1;
    *out_texture = result;
    return GB_METAL_OK;

    });}

extern "C" void gb_metal_texture_retain(struct gb_metal_texture *texture)
{
    if (texture && texture->refs != UINT32_MAX)
        ++texture->refs;
}

extern "C" void gb_metal_texture_release(struct gb_metal_texture *texture)
{
    if (!texture || !texture->refs)
        return;
    if (--texture->refs == 0)
        delete texture;
}

extern "C" uint32_t gb_metal_texture_width(const struct gb_metal_texture *texture)
{
    return texture ? texture->width : 0;
}

extern "C" uint32_t gb_metal_texture_height(const struct gb_metal_texture *texture)
{
    return texture ? texture->height : 0;
}

extern "C" int gb_metal_texture_clear(struct gb_metal_context *context,
        struct gb_metal_texture *texture, const double color[4], uint32_t timeout_ms,
        char *error_buffer, size_t error_capacity)
{
    return with_autorelease_pool([&]() -> int {
    if (validate_context(context, error_buffer, error_capacity) != GB_METAL_OK ||
        !texture || texture->context != context || !color) {
        set_error(error_buffer, error_capacity, "invalid Metal clear arguments");
        return GB_METAL_INVALID_ARGUMENT;
    }
    for (size_t i = 0; i < 4; ++i) {
        if (!std::isfinite(color[i])) {
            set_error(error_buffer, error_capacity, "clear color contains a non-finite value");
            return GB_METAL_INVALID_ARGUMENT;
        }
    }
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = texture->texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(color[0], color[1], color[2], color[3]);
    id<MTLCommandBuffer> command = [context->queue commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [command renderCommandEncoderWithDescriptor:pass];
    if (!encoder) {
        set_error(error_buffer, error_capacity, "creating Metal clear encoder failed");
        return GB_METAL_DEVICE_ERROR;
    }
    [encoder endEncoding];
    return wait_command(command, timeout_ms, error_buffer, error_capacity);

    });}

extern "C" int gb_metal_texture_copy(struct gb_metal_context *context,
        struct gb_metal_texture *source, struct gb_metal_texture *destination,
        uint32_t timeout_ms, char *error_buffer, size_t error_capacity)
{
    return with_autorelease_pool([&]() -> int {
    if (validate_context(context, error_buffer, error_capacity) != GB_METAL_OK ||
        !source || !destination || source->context != context || destination->context != context ||
        source->width != destination->width || source->height != destination->height) {
        set_error(error_buffer, error_capacity, "invalid Metal copy arguments");
        return GB_METAL_INVALID_ARGUMENT;
    }
    id<MTLCommandBuffer> command = [context->queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
    if (!blit) {
        set_error(error_buffer, error_capacity, "creating Metal copy encoder failed");
        return GB_METAL_DEVICE_ERROR;
    }
    [blit copyFromTexture:source->texture sourceSlice:0 sourceLevel:0
             sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(source->width, source->height, 1)
                toTexture:destination->texture destinationSlice:0 destinationLevel:0
             destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
    return wait_command(command, timeout_ms, error_buffer, error_capacity);

    });}

extern "C" int gb_metal_texture_readback(struct gb_metal_context *context,
        struct gb_metal_texture *texture, uint8_t *output_rgba, size_t output_capacity,
        uint32_t timeout_ms, char *error_buffer, size_t error_capacity)
{
    return with_autorelease_pool([&]() -> int {
    if (validate_context(context, error_buffer, error_capacity) != GB_METAL_OK ||
        !texture || texture->context != context || !output_rgba) {
        set_error(error_buffer, error_capacity, "invalid Metal readback arguments");
        return GB_METAL_INVALID_ARGUMENT;
    }
    const size_t row_bytes = (size_t)texture->width * 4;
    const size_t total = row_bytes * texture->height;
    if (output_capacity < total || total / 4 != (size_t)texture->width * texture->height) {
        set_error(error_buffer, error_capacity, "Metal readback size overflows or is too small");
        return GB_METAL_INVALID_ARGUMENT;
    }
    id<MTLBuffer> readback = [context->device newBufferWithLength:total
            options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> command = [context->queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
    if (!readback || !command || !blit) {
        set_error(error_buffer, error_capacity, "allocating Metal readback failed");
        return GB_METAL_OUT_OF_MEMORY;
    }
    [blit copyFromTexture:texture->texture sourceSlice:0 sourceLevel:0
             sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(texture->width, texture->height, 1)
                  toBuffer:readback destinationOffset:0 destinationBytesPerRow:row_bytes
      destinationBytesPerImage:total];
    [blit endEncoding];
    int result = wait_command(command, timeout_ms, error_buffer, error_capacity);
    if (result == GB_METAL_OK)
        memcpy(output_rgba, readback.contents, total);
    return result;

    });}

extern "C" int gb_metal_buffer_create(struct gb_metal_context *context,
        const void *data, size_t size, struct gb_metal_buffer **out_buffer,
        char *error_buffer, size_t error_capacity)
{
    return with_autorelease_pool([&]() -> int {
    if (out_buffer)
        *out_buffer = nullptr;
    if (validate_context(context, error_buffer, error_capacity) != GB_METAL_OK ||
        !out_buffer || !size || size > 64u * 1024u * 1024u) {
        set_error(error_buffer, error_capacity, "invalid Metal buffer arguments");
        return GB_METAL_INVALID_ARGUMENT;
    }
    id<MTLBuffer> buffer = data ? [context->device newBufferWithBytes:data length:size
            options:MTLResourceStorageModeShared] :
            [context->device newBufferWithLength:size options:MTLResourceStorageModeShared];
    if (!buffer) {
        set_error(error_buffer, error_capacity, "allocating Metal buffer failed");
        return GB_METAL_OUT_OF_MEMORY;
    }
    gb_metal_buffer *result = new (std::nothrow) gb_metal_buffer{};
    if (!result) {
        set_error(error_buffer, error_capacity, "allocating Metal buffer wrapper failed");
        return GB_METAL_OUT_OF_MEMORY;
    }
    result->context = context;
    result->buffer = buffer;
    result->size = size;
    result->refs = 1;
    *out_buffer = result;
    return GB_METAL_OK;

    });}

extern "C" void gb_metal_buffer_retain(struct gb_metal_buffer *buffer)
{
    if (buffer && buffer->refs != UINT32_MAX)
        ++buffer->refs;
}

extern "C" void gb_metal_buffer_release(struct gb_metal_buffer *buffer)
{
    if (!buffer || !buffer->refs)
        return;
    if (--buffer->refs == 0)
        delete buffer;
}

extern "C" int gb_metal_shader_create(struct gb_metal_context *context,
        const void *dxbc, size_t dxbc_size, enum gb_metal_shader_stage stage,
        struct gb_metal_shader **out_shader, char *error_buffer, size_t error_capacity)
{
    return with_autorelease_pool([&]() -> int {
    if (out_shader)
        *out_shader = nullptr;
    if (validate_context(context, error_buffer, error_capacity) != GB_METAL_OK ||
        !out_shader || !dxbc || !dxbc_size || dxbc_size > kMaxDxbcBytes ||
        (stage != GB_METAL_SHADER_VERTEX && stage != GB_METAL_SHADER_PIXEL)) {
        set_error(error_buffer, error_capacity, "invalid DXBC shader arguments");
        return GB_METAL_INVALID_ARGUMENT;
    }
    sm50_shader_t parsed = nullptr;
    sm50_error_t parse_error = nullptr;
    MTL_SHADER_REFLECTION reflection = {};
    try {
        if (SM50Initialize(dxbc, dxbc_size, &parsed, &reflection, &parse_error)) {
            std::string text = airconv_error(parse_error);
            set_error(error_buffer, error_capacity, text.c_str());
            return GB_METAL_TRANSLATION_ERROR;
        }
    } catch (const std::bad_alloc &) {
        if (parsed) SM50Destroy(parsed);
        set_error(error_buffer, error_capacity, "DXMT shader validation allocation failed");
        return GB_METAL_OUT_OF_MEMORY;
    } catch (...) {
        if (parsed) SM50Destroy(parsed);
        set_error(error_buffer, error_capacity, "DXMT shader validation threw an unknown exception");
        return GB_METAL_DEVICE_ERROR;
    }
    SM50Destroy(parsed);
    gb_metal_shader *result = new (std::nothrow) gb_metal_shader{};
    if (!result) {
        set_error(error_buffer, error_capacity, "allocating DXBC shader wrapper failed");
        return GB_METAL_OUT_OF_MEMORY;
    }
    result->context = context;
    try {
        result->dxbc.assign((const uint8_t *)dxbc, (const uint8_t *)dxbc + dxbc_size);
    } catch (const std::bad_alloc &) {
        delete result;
        set_error(error_buffer, error_capacity, "allocating DXBC shader bytes failed");
        return GB_METAL_OUT_OF_MEMORY;
    }
    result->stage = stage;
    result->refs = 1;
    *out_shader = result;
    return GB_METAL_OK;

    });}

extern "C" void gb_metal_shader_retain(struct gb_metal_shader *shader)
{
    if (shader && shader->refs != UINT32_MAX)
        ++shader->refs;
}

extern "C" void gb_metal_shader_release(struct gb_metal_shader *shader)
{
    if (!shader || !shader->refs)
        return;
    if (--shader->refs == 0)
        delete shader;
}

extern "C" int gb_metal_input_layout_create(struct gb_metal_context *context,
        const struct gb_metal_input_element *elements, size_t element_count,
        uint32_t stride, struct gb_metal_input_layout **out_layout,
        char *error_buffer, size_t error_capacity)
{
    return with_autorelease_pool([&]() -> int {
    if (out_layout)
        *out_layout = nullptr;
    if (validate_context(context, error_buffer, error_capacity) != GB_METAL_OK ||
        !out_layout || !elements || !element_count || element_count > kMaxAttributes || !stride) {
        set_error(error_buffer, error_capacity, "invalid Metal input layout arguments");
        return GB_METAL_INVALID_ARGUMENT;
    }
    gb_metal_input_layout *result = new (std::nothrow) gb_metal_input_layout{};
    if (!result) {
        set_error(error_buffer, error_capacity, "allocating Metal input layout failed");
        return GB_METAL_OUT_OF_MEMORY;
    }
    result->context = context;
    result->stride = stride;
    result->refs = 1;
    try {
        result->elements.assign(elements, elements + element_count);
    } catch (const std::bad_alloc &) {
        delete result;
        set_error(error_buffer, error_capacity, "allocating Metal input layout elements failed");
        return GB_METAL_OUT_OF_MEMORY;
    }
    for (const gb_metal_input_element &element : result->elements) {
        uint32_t element_size = element.format == GB_METAL_VERTEX_FLOAT ? 4 :
                element.format == GB_METAL_VERTEX_FLOAT2 ? 8 :
                element.format == GB_METAL_VERTEX_FLOAT3 ? 12 :
                element.format == GB_METAL_VERTEX_FLOAT4 ? 16 : 0;
        if (element.buffer_index >= 31 || element.offset > stride ||
            element_size > stride - element.offset || element_size == 0 ||
            element.step_function > 1) {
            delete result;
            set_error(error_buffer, error_capacity, "unsupported or invalid Metal input layout element");
            return GB_METAL_INVALID_ARGUMENT;
        }
    }
    *out_layout = result;
    return GB_METAL_OK;

    });}

extern "C" void gb_metal_input_layout_retain(struct gb_metal_input_layout *layout)
{
    if (layout && layout->refs != UINT32_MAX)
        ++layout->refs;
}

extern "C" void gb_metal_input_layout_release(struct gb_metal_input_layout *layout)
{
    if (!layout || !layout->refs)
        return;
    if (--layout->refs == 0)
        delete layout;
}

extern "C" int gb_metal_draw_pipeline_create(struct gb_metal_context *context,
        struct gb_metal_shader *vertex_shader, struct gb_metal_shader *pixel_shader,
        struct gb_metal_input_layout *input_layout, struct gb_metal_pipeline **out_pipeline,
        char *error_buffer, size_t error_capacity)
{
    return with_autorelease_pool([&]() -> int {
    if (out_pipeline)
        *out_pipeline = nullptr;
    if (validate_context(context, error_buffer, error_capacity) != GB_METAL_OK ||
        !out_pipeline || !vertex_shader || !pixel_shader || !input_layout ||
        vertex_shader->context != context || pixel_shader->context != context ||
        input_layout->context != context || vertex_shader->stage != GB_METAL_SHADER_VERTEX ||
        pixel_shader->stage != GB_METAL_SHADER_PIXEL) {
        set_error(error_buffer, error_capacity, "invalid Metal draw pipeline arguments");
        return GB_METAL_INVALID_ARGUMENT;
    }
    id<MTLLibrary> vertex_library = nil;
    try {
        vertex_library = load_library_with_layout(context->device,
                vertex_shader->dxbc.data(), vertex_shader->dxbc.size(), input_layout,
                error_buffer, error_capacity);
    } catch (const std::bad_alloc &) {
        set_error(error_buffer, error_capacity, "allocating DXMT vertex translation state failed");
        return GB_METAL_OUT_OF_MEMORY;
    } catch (...) {
        set_error(error_buffer, error_capacity, "DXMT vertex translation threw an unknown exception");
        return GB_METAL_DEVICE_ERROR;
    }
    if (!vertex_library)
        return GB_METAL_TRANSLATION_ERROR;
    id<MTLLibrary> pixel_library = nil;
    try {
        pixel_library = load_library_with_layout(context->device,
                pixel_shader->dxbc.data(), pixel_shader->dxbc.size(), nullptr,
                error_buffer, error_capacity);
    } catch (const std::bad_alloc &) {
        set_error(error_buffer, error_capacity, "allocating DXMT pixel translation state failed");
        return GB_METAL_OUT_OF_MEMORY;
    } catch (...) {
        set_error(error_buffer, error_capacity, "DXMT pixel translation threw an unknown exception");
        return GB_METAL_DEVICE_ERROR;
    }
    if (!pixel_library)
        return GB_METAL_TRANSLATION_ERROR;
    id<MTLFunction> vertex_function = [vertex_library newFunctionWithName:@"shader_main"];
    id<MTLFunction> pixel_function = [pixel_library newFunctionWithName:@"shader_main"];
    if (!vertex_function || !pixel_function) {
        set_error(error_buffer, error_capacity, "DXMT Metal library has no shader_main function");
        return GB_METAL_TRANSLATION_ERROR;
    }
    MTLRenderPipelineDescriptor *pipeline_descriptor = [[MTLRenderPipelineDescriptor alloc] init];
    pipeline_descriptor.vertexFunction = vertex_function;
    pipeline_descriptor.fragmentFunction = pixel_function;
    pipeline_descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    NSError *metal_error = nil;
    id<MTLRenderPipelineState> state =
            [context->device newRenderPipelineStateWithDescriptor:pipeline_descriptor error:&metal_error];
    if (!state) {
        set_error_ns(error_buffer, error_capacity, metal_error.localizedDescription);
        return GB_METAL_DEVICE_ERROR;
    }
    BridgeDrawPipeline *draw = new (std::nothrow) BridgeDrawPipeline{};
    gb_metal_pipeline *result = new (std::nothrow) gb_metal_pipeline{};
    if (!draw || !result) {
        delete draw;
        delete result;
        set_error(error_buffer, error_capacity, "allocating Metal draw pipeline failed");
        return GB_METAL_OUT_OF_MEMORY;
    }
    draw->context = context;
    draw->pipeline = state;
    draw->adapter_name = context->adapter_name;
    draw->stride = input_layout->stride;
    draw->refs = 1;
    result->impl = nullptr;
    result->draw_impl = draw;
    result->draw_adapter_name = context->adapter_name;
    *out_pipeline = result;
    return GB_METAL_OK;

    });}

extern "C" void gb_metal_draw_pipeline_retain(struct gb_metal_pipeline *pipeline)
{
    if (pipeline && pipeline->draw_impl && pipeline->draw_impl->refs != UINT32_MAX)
        ++pipeline->draw_impl->refs;
}

extern "C" void gb_metal_draw_pipeline_release(struct gb_metal_pipeline *pipeline)
{
    if (!pipeline || !pipeline->draw_impl || !pipeline->draw_impl->refs)
        return;
    if (--pipeline->draw_impl->refs == 0) {
        destroy_draw_pipeline(pipeline->draw_impl);
        pipeline->draw_impl = nullptr;
        delete pipeline;
    }
}

static int gb_metal_draw_impl(struct gb_metal_context *context,
        struct gb_metal_pipeline *pipeline, struct gb_metal_texture *target,
        struct gb_metal_buffer *vertex_buffer, uint32_t vertex_count,
        uint32_t vertex_offset, uint32_t timeout_ms,
        char *error_buffer, size_t error_capacity)
{
    if (validate_context(context, error_buffer, error_capacity) != GB_METAL_OK ||
        !pipeline || !pipeline->draw_impl || !target || !vertex_buffer ||
        target->context != context || vertex_buffer->context != context ||
        pipeline->draw_impl->context != context || !vertex_count || vertex_count > (1u << 20)) {
        set_error(error_buffer, error_capacity, "invalid or unbound Metal draw state");
        return GB_METAL_INVALID_ARGUMENT;
    }
    const uint64_t last_vertex = (uint64_t)vertex_offset + vertex_count;
    if (last_vertex > UINT64_MAX / pipeline->draw_impl->stride ||
        last_vertex * pipeline->draw_impl->stride > vertex_buffer->size) {
        set_error(error_buffer, error_capacity, "Metal draw vertex range exceeds buffer");
        return GB_METAL_INVALID_ARGUMENT;
    }
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target->texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> command = [context->queue commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [command renderCommandEncoderWithDescriptor:pass];
    if (!encoder) {
        set_error(error_buffer, error_capacity, "creating Metal draw encoder failed");
        return GB_METAL_DEVICE_ERROR;
    }
    [encoder setRenderPipelineState:pipeline->draw_impl->pipeline];
    struct VertexBufferEntry {
        uint64_t buffer_handle;
        uint32_t stride;
        uint32_t length;
    };
    id<MTLBuffer> argument_buffer = [context->device newBufferWithLength:sizeof(VertexBufferEntry)
            options:MTLResourceStorageModeShared];
    if (!argument_buffer || !vertex_buffer->buffer.gpuAddress) {
        [encoder endEncoding];
        set_error(error_buffer, error_capacity, "allocating Metal vertex-buffer argument table failed");
        return GB_METAL_OUT_OF_MEMORY;
    }
    VertexBufferEntry *entry = (VertexBufferEntry *)argument_buffer.contents;
    entry->buffer_handle = vertex_buffer->buffer.gpuAddress;
    entry->stride = pipeline->draw_impl->stride;
    entry->length = (uint32_t)std::min<size_t>(vertex_buffer->size, UINT32_MAX);
    [encoder useResource:vertex_buffer->buffer usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
    [encoder setVertexBuffer:argument_buffer offset:0 atIndex:16];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:vertex_offset vertexCount:vertex_count];
    [encoder endEncoding];
    return wait_command(command, timeout_ms, error_buffer, error_capacity);
}

extern "C" int gb_metal_draw(struct gb_metal_context *context,
        struct gb_metal_pipeline *pipeline, struct gb_metal_texture *target,
        struct gb_metal_buffer *vertex_buffer, uint32_t vertex_count,
        uint32_t vertex_offset, uint32_t timeout_ms,
        char *error_buffer, size_t error_capacity)
{
    @autoreleasepool {
        return gb_metal_draw_impl(context, pipeline, target, vertex_buffer,
                vertex_count, vertex_offset, timeout_ms, error_buffer, error_capacity);
    }
}
