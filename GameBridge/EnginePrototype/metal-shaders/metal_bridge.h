#ifndef GAMEBRIDGE_METAL_BRIDGE_H
#define GAMEBRIDGE_METAL_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum gb_metal_status {
    GB_METAL_OK = 0,
    GB_METAL_INVALID_ARGUMENT = -1,
    GB_METAL_TRANSLATION_ERROR = -2,
    GB_METAL_DEVICE_ERROR = -3,
    GB_METAL_TIMEOUT = -4,
    GB_METAL_OUT_OF_MEMORY = -5,
};

/* Values match the corresponding MTLVertexFormat values for this ABI slice. */
enum gb_metal_vertex_format {
    GB_METAL_VERTEX_FLOAT = 28,
    GB_METAL_VERTEX_FLOAT2 = 29,
    GB_METAL_VERTEX_FLOAT3 = 30,
    GB_METAL_VERTEX_FLOAT4 = 31,
};

struct gb_metal_vertex_attribute {
    uint32_t format;
    uint32_t offset;
    uint32_t buffer_index;
};

struct gb_metal_vertex_layout {
    const struct gb_metal_vertex_attribute *attributes;
    size_t attribute_count;
    uint32_t stride;
};

struct gb_metal_pipeline;

struct gb_metal_context;
struct gb_metal_texture;
struct gb_metal_buffer;
struct gb_metal_shader;
struct gb_metal_input_layout;

enum gb_metal_shader_stage {
    GB_METAL_SHADER_VERTEX = 0,
    GB_METAL_SHADER_PIXEL = 1,
};

struct gb_metal_input_element {
    /* DXMT SM50 register number, not the Metal attribute array index. */
    uint32_t register_index;
    uint32_t format;
    uint32_t offset;
    uint32_t buffer_index;
    uint32_t step_function;
    uint32_t step_rate;
};

/*
 * Converts and loads raw SM5 DXBC in-process.  The returned object owns the
 * Metal device, queue, libraries, and render pipeline state.
 */
int gb_metal_pipeline_create(const void *vertex_dxbc, size_t vertex_size,
        const void *pixel_dxbc, size_t pixel_size,
        const struct gb_metal_vertex_layout *layout,
        uint32_t width, uint32_t height,
        struct gb_metal_pipeline **out_pipeline,
        char *error_buffer, size_t error_capacity);

void gb_metal_pipeline_destroy(struct gb_metal_pipeline *pipeline);

const char *gb_metal_pipeline_adapter_name(const struct gb_metal_pipeline *pipeline);

/* Renders one triangle-list draw and copies packed RGBA8 readback to output. */
int gb_metal_pipeline_draw(struct gb_metal_pipeline *pipeline,
        const void *vertex_data, size_t vertex_bytes,
        uint32_t vertex_count,
        uint8_t *output_rgba, size_t output_capacity,
        uint32_t timeout_ms,
        char *error_buffer, size_t error_capacity);

/* Persistent native Metal resources used by the WIE D3D11 bridge. */
int gb_metal_context_create(struct gb_metal_context **out_context,
        char *error_buffer, size_t error_capacity);
void gb_metal_context_destroy(struct gb_metal_context *context);
const char *gb_metal_context_adapter_name(const struct gb_metal_context *context);

int gb_metal_texture_create(struct gb_metal_context *context,
        uint32_t width, uint32_t height,
        struct gb_metal_texture **out_texture,
        char *error_buffer, size_t error_capacity);
void gb_metal_texture_retain(struct gb_metal_texture *texture);
void gb_metal_texture_release(struct gb_metal_texture *texture);
uint32_t gb_metal_texture_width(const struct gb_metal_texture *texture);
uint32_t gb_metal_texture_height(const struct gb_metal_texture *texture);
int gb_metal_texture_clear(struct gb_metal_context *context,
        struct gb_metal_texture *texture, const double color[4],
        uint32_t timeout_ms, char *error_buffer, size_t error_capacity);
int gb_metal_texture_copy(struct gb_metal_context *context,
        struct gb_metal_texture *source, struct gb_metal_texture *destination,
        uint32_t timeout_ms, char *error_buffer, size_t error_capacity);
int gb_metal_texture_readback(struct gb_metal_context *context,
        struct gb_metal_texture *texture, uint8_t *output_rgba,
        size_t output_capacity, uint32_t timeout_ms,
        char *error_buffer, size_t error_capacity);

int gb_metal_buffer_create(struct gb_metal_context *context,
        const void *data, size_t size, struct gb_metal_buffer **out_buffer,
        char *error_buffer, size_t error_capacity);
void gb_metal_buffer_retain(struct gb_metal_buffer *buffer);
void gb_metal_buffer_release(struct gb_metal_buffer *buffer);

int gb_metal_shader_create(struct gb_metal_context *context,
        const void *dxbc, size_t dxbc_size, enum gb_metal_shader_stage stage,
        struct gb_metal_shader **out_shader,
        char *error_buffer, size_t error_capacity);
void gb_metal_shader_retain(struct gb_metal_shader *shader);
void gb_metal_shader_release(struct gb_metal_shader *shader);

int gb_metal_input_layout_create(struct gb_metal_context *context,
        const struct gb_metal_input_element *elements, size_t element_count,
        uint32_t stride, struct gb_metal_input_layout **out_layout,
        char *error_buffer, size_t error_capacity);
void gb_metal_input_layout_retain(struct gb_metal_input_layout *layout);
void gb_metal_input_layout_release(struct gb_metal_input_layout *layout);

int gb_metal_draw_pipeline_create(struct gb_metal_context *context,
        struct gb_metal_shader *vertex_shader,
        struct gb_metal_shader *pixel_shader,
        struct gb_metal_input_layout *input_layout,
        struct gb_metal_pipeline **out_pipeline,
        char *error_buffer, size_t error_capacity);
void gb_metal_draw_pipeline_retain(struct gb_metal_pipeline *pipeline);
void gb_metal_draw_pipeline_release(struct gb_metal_pipeline *pipeline);
int gb_metal_draw(struct gb_metal_context *context,
        struct gb_metal_pipeline *pipeline, struct gb_metal_texture *target,
        struct gb_metal_buffer *vertex_buffer, uint32_t vertex_count,
        uint32_t vertex_offset, uint32_t timeout_ms,
        char *error_buffer, size_t error_capacity);

#ifdef __cplusplus
}
#endif

#endif
