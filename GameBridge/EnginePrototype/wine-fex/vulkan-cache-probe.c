/* Build vulkan-cache-probe.comp with glslang -V --vn compute_spv first. */
#define VK_NO_PROTOTYPES
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <vulkan/vulkan.h>

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "vulkan-cache-probe-spv.h"

#define CHECK(call)                                                         \
    do {                                                                    \
        VkResult result = (call);                                           \
        if (result != VK_SUCCESS) {                                         \
            fprintf(stderr, "%s returned %d\n", #call, result);               \
            return EXIT_FAILURE;                                            \
        }                                                                   \
    } while (0)

#define LOAD(get, handle, name)                                              \
    PFN_##name name = (PFN_##name)get(handle, #name);                          \
    if (!name) {                                                            \
        fprintf(stderr, "Could not load %s\n", #name);                        \
        return EXIT_FAILURE;                                                \
    }
#define INSTANCE(name) LOAD(vkGetInstanceProcAddr, instance, name)
#define DEVICE(name) LOAD(vkGetDeviceProcAddr, device, name)

static void *load_cache(const char *path, size_t *size)
{
    FILE *file = fopen(path, "rb");
    if (!file)
        return NULL;
    long length = fseek(file, 0, SEEK_END) == 0 ? ftell(file) : -1;
    void *data = NULL;
    if (length > 0 && length <= 64 * 1024 * 1024 && fseek(file, 0, SEEK_SET) == 0) {
        data = malloc(length);
        if (data && fread(data, 1, length, file) == (size_t)length)
            *size = length;
        else {
            free(data);
            data = NULL;
        }
    }
    fclose(file);
    return data;
}

int main(int argc, char **argv)
{
    enum { pipeline_count = 64 };
    if (argc < 2 || argc > 3) {
        fprintf(stderr, "usage: vulkan-cache-probe.exe OUTPUT [INPUT] | --internal\n");
        return EXIT_FAILURE;
    }
    const int internal = argc == 2 && strcmp(argv[1], "--internal") == 0;
    HMODULE vulkan = LoadLibraryW(L"vulkan-1.dll");
    if (!vulkan)
        return EXIT_FAILURE;
    PFN_vkGetInstanceProcAddr vkGetInstanceProcAddr =
        (PFN_vkGetInstanceProcAddr)GetProcAddress(vulkan, "vkGetInstanceProcAddr");
    if (!vkGetInstanceProcAddr)
        return EXIT_FAILURE;

    LOAD(vkGetInstanceProcAddr, VK_NULL_HANDLE, vkCreateInstance);
    VkApplicationInfo app = {
        .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "GameBridge Vulkan Cache Probe",
        .apiVersion = VK_API_VERSION_1_3,
    };
    VkInstanceCreateInfo instance_info = {
        .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &app,
    };
    VkInstance instance;
    CHECK(vkCreateInstance(&instance_info, NULL, &instance));
    INSTANCE(vkEnumeratePhysicalDevices);
    INSTANCE(vkGetPhysicalDeviceProperties2);
    INSTANCE(vkGetPhysicalDeviceQueueFamilyProperties);
    INSTANCE(vkCreateDevice);
    INSTANCE(vkGetDeviceProcAddr);
    INSTANCE(vkDestroyInstance);

    uint32_t count = 0;
    CHECK(vkEnumeratePhysicalDevices(instance, &count, NULL));
    VkPhysicalDevice physical;
    if (count != 1) {
        fprintf(stderr, "Select one KosmicKrisp ICD (found %u devices)\n", count);
        return EXIT_FAILURE;
    }
    CHECK(vkEnumeratePhysicalDevices(instance, &count, &physical));
    VkPhysicalDeviceDriverProperties driver = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES,
    };
    VkPhysicalDeviceProperties2 properties = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &driver,
    };
    vkGetPhysicalDeviceProperties2(physical, &properties);
    printf("device=%s driver=%s info=%s\n", properties.properties.deviceName,
           driver.driverName, driver.driverInfo);
    if (strcmp(driver.driverName, "KosmicKrisp") != 0)
        return EXIT_FAILURE;

    vkGetPhysicalDeviceQueueFamilyProperties(physical, &count, NULL);
    VkQueueFamilyProperties *families = calloc(count, sizeof(*families));
    if (!families)
        return EXIT_FAILURE;
    vkGetPhysicalDeviceQueueFamilyProperties(physical, &count, families);
    uint32_t family = 0;
    while (family < count && !(families[family].queueFlags & VK_QUEUE_COMPUTE_BIT))
        family++;
    free(families);
    if (family == count)
        return EXIT_FAILURE;

    float priority = 1;
    VkDeviceQueueCreateInfo queue = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = family, .queueCount = 1, .pQueuePriorities = &priority,
    };
    VkDeviceCreateInfo device_info = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .queueCreateInfoCount = 1, .pQueueCreateInfos = &queue,
    };
    VkDevice device;
    CHECK(vkCreateDevice(physical, &device_info, NULL, &device));
    DEVICE(vkCreateShaderModule);
    DEVICE(vkCreateDescriptorSetLayout);
    DEVICE(vkCreatePipelineLayout);
    DEVICE(vkCreatePipelineCache);
    DEVICE(vkCreateComputePipelines);
    DEVICE(vkGetPipelineCacheData);
    DEVICE(vkDestroyPipeline);
    DEVICE(vkDestroyPipelineCache);
    DEVICE(vkDestroyPipelineLayout);
    DEVICE(vkDestroyDescriptorSetLayout);
    DEVICE(vkDestroyShaderModule);
    DEVICE(vkDestroyDevice);

    VkShaderModuleCreateInfo shader_info = {
        .sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
        .codeSize = sizeof(compute_spv), .pCode = compute_spv,
    };
    VkShaderModule shader;
    CHECK(vkCreateShaderModule(device, &shader_info, NULL, &shader));
    VkDescriptorSetLayoutBinding binding = {
        .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
        .descriptorCount = 1, .stageFlags = VK_SHADER_STAGE_COMPUTE_BIT,
    };
    VkDescriptorSetLayoutCreateInfo set_info = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        .bindingCount = 1, .pBindings = &binding,
    };
    VkDescriptorSetLayout set;
    CHECK(vkCreateDescriptorSetLayout(device, &set_info, NULL, &set));
    VkPipelineLayoutCreateInfo layout_info = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
        .setLayoutCount = 1, .pSetLayouts = &set,
    };
    VkPipelineLayout layout;
    CHECK(vkCreatePipelineLayout(device, &layout_info, NULL, &layout));

    size_t input_size = 0;
    void *input = argc == 3 ? load_cache(argv[2], &input_size) : NULL;
    if (argc == 3 && !input) {
        fprintf(stderr, "Could not read input pipeline cache\n");
        return EXIT_FAILURE;
    }
    VkPipelineCacheCreateInfo cache_info = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO,
        .initialDataSize = input_size, .pInitialData = input,
    };
    VkPipelineCache cache = VK_NULL_HANDLE;
    if (!internal)
        CHECK(vkCreatePipelineCache(device, &cache_info, NULL, &cache));
    free(input);

    LARGE_INTEGER frequency, start, end;
    QueryPerformanceFrequency(&frequency);
    unsigned application_hits = 0;
    VkPipeline pipelines[pipeline_count];
    QueryPerformanceCounter(&start);
    for (uint32_t variant = 1; variant <= pipeline_count; variant++) {
        VkSpecializationMapEntry entry = { .size = sizeof(variant) };
        VkSpecializationInfo specialization = {
            .mapEntryCount = 1, .pMapEntries = &entry,
            .dataSize = sizeof(variant), .pData = &variant,
        };
        VkPipelineCreationFeedback feedback = { 0 };
        VkPipelineCreationFeedbackCreateInfo feedback_info = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_CREATION_FEEDBACK_CREATE_INFO,
            .pPipelineCreationFeedback = &feedback,
        };
        VkComputePipelineCreateInfo info = {
            .sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO,
            .pNext = &feedback_info,
            .stage = {
                .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
                .stage = VK_SHADER_STAGE_COMPUTE_BIT,
                .module = shader, .pName = "main", .pSpecializationInfo = &specialization,
            },
            .layout = layout,
        };
        CHECK(vkCreateComputePipelines(device, cache, 1, &info, NULL, &pipelines[variant - 1]));
        if (feedback.flags & VK_PIPELINE_CREATION_FEEDBACK_APPLICATION_PIPELINE_CACHE_HIT_BIT)
            application_hits++;
    }
    QueryPerformanceCounter(&end);

    size_t output_size = 0;
    if (!internal) {
        CHECK(vkGetPipelineCacheData(device, cache, &output_size, NULL));
        if (output_size <= sizeof(VkPipelineCacheHeaderVersionOne)) {
            fprintf(stderr, "Pipeline cache contains only %zu bytes\n", output_size);
            return EXIT_FAILURE;
        }
        void *output = malloc(output_size);
        if (!output)
            return EXIT_FAILURE;
        CHECK(vkGetPipelineCacheData(device, cache, &output_size, output));
        FILE *file = fopen(argv[1], "wb");
        if (!file)
            return EXIT_FAILURE;
        const size_t written = fwrite(output, 1, output_size, file);
        if (fclose(file) != 0 || written != output_size)
            return EXIT_FAILURE;
        free(output);
    }
    printf("pipelines=%u create_ms=%.3f application_hits=%u cache_in_bytes=%zu cache_out_bytes=%zu\n",
           pipeline_count, (end.QuadPart - start.QuadPart) * 1000.0 / frequency.QuadPart,
           application_hits, input_size, output_size);

    for (unsigned index = 0; index < pipeline_count; index++)
        vkDestroyPipeline(device, pipelines[index], NULL);
    if (!internal)
        vkDestroyPipelineCache(device, cache, NULL);
    vkDestroyPipelineLayout(device, layout, NULL);
    vkDestroyDescriptorSetLayout(device, set, NULL);
    vkDestroyShaderModule(device, shader, NULL);
    vkDestroyDevice(device, NULL);
    vkDestroyInstance(instance, NULL);
    FreeLibrary(vulkan);
    return EXIT_SUCCESS;
}
