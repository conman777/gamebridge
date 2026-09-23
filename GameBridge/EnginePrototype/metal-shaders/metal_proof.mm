#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dispatch/dispatch.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int fail(NSError *error, const char *what)
{
    fprintf(stderr, "%s: %s\n", what, error ? error.localizedDescription.UTF8String : "unknown error");
    return 1;
}

static NSData *read_data(const char *path)
{
    NSData *data = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:path]];
    if (!data)
        fprintf(stderr, "read failed: %s\n", path);
    return data;
}

int main(int argc, char **argv)
{
    @autoreleasepool
    {
        if (argc != 3)
        {
            fprintf(stderr, "usage: %s vertex.metallib pixel.metallib\n", argv[0]);
            return 2;
        }

        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device)
        {
            fprintf(stderr, "Metal device unavailable\n");
            return 1;
        }
        printf("device=%s\n", device.name.UTF8String);

        NSData *vertex_data = read_data(argv[1]);
        NSData *pixel_data = read_data(argv[2]);
        if (!vertex_data || !pixel_data)
            return 1;

        NSError *error = nil;
        dispatch_data_t vertex_dispatch = dispatch_data_create(vertex_data.bytes, vertex_data.length,
                                                               dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0),
                                                               DISPATCH_DATA_DESTRUCTOR_DEFAULT);
        id<MTLLibrary> vertex_library = [device newLibraryWithData:vertex_dispatch error:&error];
        if (!vertex_library)
            return fail(error, "new vertex library");
        error = nil;
        dispatch_data_t pixel_dispatch = dispatch_data_create(pixel_data.bytes, pixel_data.length,
                                                              dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0),
                                                              DISPATCH_DATA_DESTRUCTOR_DEFAULT);
        id<MTLLibrary> pixel_library = [device newLibraryWithData:pixel_dispatch error:&error];
        if (!pixel_library)
            return fail(error, "new pixel library");

        id<MTLFunction> vertex_function = [vertex_library newFunctionWithName:@"shader_main"];
        id<MTLFunction> pixel_function = [pixel_library newFunctionWithName:@"shader_main"];
        if (!vertex_function || !pixel_function)
        {
            fprintf(stderr, "shader_main function missing (vertex=%d pixel=%d)\n",
                    vertex_function != nil, pixel_function != nil);
            return 1;
        }

        MTLVertexDescriptor *vertex_descriptor = [[MTLVertexDescriptor alloc] init];
        vertex_descriptor.attributes[0].format = MTLVertexFormatFloat2;
        vertex_descriptor.attributes[0].offset = 0;
        vertex_descriptor.attributes[0].bufferIndex = 0;
        vertex_descriptor.attributes[1].format = MTLVertexFormatFloat4;
        vertex_descriptor.attributes[1].offset = sizeof(float) * 2;
        vertex_descriptor.attributes[1].bufferIndex = 0;
        vertex_descriptor.layouts[0].stride = sizeof(float) * 6;
        vertex_descriptor.layouts[0].stepFunction = MTLVertexStepFunctionPerVertex;

        MTLRenderPipelineDescriptor *pipeline_descriptor = [[MTLRenderPipelineDescriptor alloc] init];
        pipeline_descriptor.vertexFunction = vertex_function;
        pipeline_descriptor.fragmentFunction = pixel_function;
        pipeline_descriptor.vertexDescriptor = vertex_descriptor;
        pipeline_descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        id<MTLRenderPipelineState> pipeline = [device newRenderPipelineStateWithDescriptor:pipeline_descriptor error:&error];
        if (!pipeline)
            return fail(error, "new render pipeline");

        const NSUInteger width = 64, height = 64;
        MTLTextureDescriptor *texture_descriptor =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                width:width height:height mipmapped:NO];
        texture_descriptor.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> texture = [device newTextureWithDescriptor:texture_descriptor];
        if (!texture)
        {
            fprintf(stderr, "new render texture failed\n");
            return 1;
        }

        const float vertices[] = {
            -0.8f, -0.8f, 1.0f, 0.0f, 0.0f, 1.0f,
             0.0f,  0.8f, 0.0f, 1.0f, 0.0f, 1.0f,
             0.8f, -0.8f, 0.0f, 0.0f, 1.0f, 1.0f,
        };
        id<MTLBuffer> vertex_buffer = [device newBufferWithBytes:vertices
                                                            length:sizeof(vertices)
                                                           options:MTLResourceStorageModeShared];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLCommandBuffer> command_buffer = [queue commandBuffer];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = texture;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 1.0);
        id<MTLRenderCommandEncoder> encoder = [command_buffer renderCommandEncoderWithDescriptor:pass];
        [encoder setRenderPipelineState:pipeline];
        [encoder setVertexBuffer:vertex_buffer offset:0 atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [encoder endEncoding];

        const NSUInteger row_bytes = width * 4;
        id<MTLBuffer> readback = [device newBufferWithLength:row_bytes * height
                                                      options:MTLResourceStorageModeShared];
        id<MTLBlitCommandEncoder> blit = [command_buffer blitCommandEncoder];
        [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                   sourceSize:MTLSizeMake(width, height, 1) toBuffer:readback destinationOffset:0
            destinationBytesPerRow:row_bytes destinationBytesPerImage:row_bytes * height];
        [blit endEncoding];
        [command_buffer commit];
        [command_buffer waitUntilCompleted];
        if (command_buffer.status != MTLCommandBufferStatusCompleted)
        {
            fprintf(stderr, "command buffer status=%ld error=%s\n", (long)command_buffer.status,
                    command_buffer.error.localizedDescription.UTF8String ?: "none");
            return 1;
        }

        const uint8_t *pixels = (const uint8_t *)readback.contents;
        const uint8_t *center = pixels + (height / 2) * row_bytes + (width / 2) * 4;
        printf("center_rgba=%u,%u,%u,%u\n", center[0], center[1], center[2], center[3]);
        if (center[3] == 0 || (center[0] == 0 && center[1] == 0 && center[2] == 0))
        {
            fprintf(stderr, "readback did not contain rendered color\n");
            return 1;
        }
        printf("render_readback=pass\n");
        return 0;
    }
}
