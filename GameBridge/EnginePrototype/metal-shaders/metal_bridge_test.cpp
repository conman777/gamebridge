#include "metal_bridge.h"

#include <fstream>
#include <iostream>
#include <vector>

static std::vector<uint8_t> read_file(const char *path)
{
    std::ifstream file(path, std::ios::binary);
    return std::vector<uint8_t>((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
}

static const uint8_t *pixel(const std::vector<uint8_t> &image, unsigned width, unsigned x, unsigned y)
{
    return &image[(y * width + x) * 4];
}

static bool near_value(uint8_t actual, uint8_t expected, uint8_t tolerance)
{
    return actual >= expected - tolerance && actual <= expected + tolerance;
}

static bool check_pixel(const char *name, const uint8_t *p, uint8_t r, uint8_t g, uint8_t b, uint8_t tolerance)
{
    std::cout << name << "=" << (unsigned)p[0] << "," << (unsigned)p[1] << ","
              << (unsigned)p[2] << "," << (unsigned)p[3] << "\n";
    return near_value(p[0], r, tolerance) && near_value(p[1], g, tolerance) &&
           near_value(p[2], b, tolerance) && p[3] == 255;
}

int main(int argc, char **argv)
{
    if (argc != 3)
    {
        std::cerr << "usage: metal_bridge_test vertex.dxbc pixel.dxbc\n";
        return 2;
    }
    const auto vertex_dxbc = read_file(argv[1]);
    const auto pixel_dxbc = read_file(argv[2]);
    if (vertex_dxbc.empty() || pixel_dxbc.empty())
    {
        std::cerr << "fixture read failed\n";
        return 1;
    }

    char error[1024] = {};
    gb_metal_pipeline *pipeline = nullptr;
    const gb_metal_vertex_attribute attributes[] = {
        {GB_METAL_VERTEX_FLOAT2, 0, 0},
        {GB_METAL_VERTEX_FLOAT4, 8, 0},
    };
    const gb_metal_vertex_layout layout = {attributes, 2, 24};

    const uint8_t malformed[] = {'B', 'A', 'D'};
    int result = gb_metal_pipeline_create(malformed, sizeof(malformed), pixel_dxbc.data(), pixel_dxbc.size(),
            &layout, 64, 64, &pipeline, error, sizeof(error));
    if (result != GB_METAL_TRANSLATION_ERROR || pipeline)
    {
        std::cerr << "malformed DXBC was accepted: result=" << result << " error=" << error << "\n";
        return 1;
    }
    std::cout << "malformed_dxbc=rejected error=" << error << "\n";

    const gb_metal_vertex_attribute invalid_attribute[] = {
        {GB_METAL_VERTEX_FLOAT2, 24, 0},
    };
    const gb_metal_vertex_layout invalid_layout = {invalid_attribute, 1, 24};
    error[0] = '\0';
    result = gb_metal_pipeline_create(vertex_dxbc.data(), vertex_dxbc.size(), pixel_dxbc.data(), pixel_dxbc.size(),
            &invalid_layout, 64, 64, &pipeline, error, sizeof(error));
    if (result != GB_METAL_INVALID_ARGUMENT || pipeline)
    {
        std::cerr << "invalid pipeline layout was accepted: result=" << result << " error=" << error << "\n";
        return 1;
    }
    std::cout << "invalid_pipeline_layout=rejected error=" << error << "\n";

    error[0] = '\0';
    result = gb_metal_pipeline_create(vertex_dxbc.data(), vertex_dxbc.size(), pixel_dxbc.data(), pixel_dxbc.size(),
            &layout, 64, 64, &pipeline, error, sizeof(error));
    if (result != GB_METAL_OK || !pipeline)
    {
        std::cerr << "valid pipeline failed: result=" << result << " error=" << error << "\n";
        return 1;
    }
    std::cout << "adapter=" << gb_metal_pipeline_adapter_name(pipeline) << "\n";

    const float vertices[] = {
        -0.8f, -0.8f, 1.0f, 0.0f, 0.0f, 1.0f,
         0.0f,  0.8f, 0.0f, 1.0f, 0.0f, 1.0f,
         0.8f, -0.8f, 0.0f, 0.0f, 1.0f, 1.0f,
    };
    std::vector<uint8_t> image(64 * 64 * 4);
    error[0] = '\0';
    result = gb_metal_pipeline_draw(pipeline, vertices, sizeof(vertices), 3,
            image.data(), image.size(), 2000, error, sizeof(error));
    if (result != GB_METAL_OK)
    {
        std::cerr << "draw failed: result=" << result << " error=" << error << "\n";
        gb_metal_pipeline_destroy(pipeline);
        return 1;
    }

    bool pass = true;
    pass &= check_pixel("background", pixel(image, 64, 0, 0), 0, 0, 0, 0);
    pass &= check_pixel("center", pixel(image, 64, 32, 32), 63, 125, 67, 10);
    const uint8_t *left = pixel(image, 64, 20, 40);
    const uint8_t *right = pixel(image, 64, 44, 40);
    std::cout << "left_interior=" << (unsigned)left[0] << "," << (unsigned)left[1] << "," << (unsigned)left[2] << "," << (unsigned)left[3] << "\n";
    std::cout << "right_interior=" << (unsigned)right[0] << "," << (unsigned)right[1] << "," << (unsigned)right[2] << "," << (unsigned)right[3] << "\n";
    pass &= near_value(left[0], 142, 12) && near_value(left[1], 85, 12) && near_value(left[2], 28, 12) && left[3] == 255;
    pass &= near_value(right[0], 23, 12) && near_value(right[1], 85, 12) && near_value(right[2], 147, 12) && right[3] == 255;
    pass &= left[0] > left[1] && left[0] > left[2] && left[3] == 255;
    pass &= right[2] > right[0] && right[2] > right[1] && right[3] == 255;
    std::cout << "draw_readback=" << (pass ? "pass" : "fail") << "\n";
    gb_metal_pipeline_destroy(pipeline);
    return pass ? 0 : 1;
}
