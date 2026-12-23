// SPDX-License-Identifier: GPL-3.0-only
// https://github.com/KhronosGroup/Vulkan-Loader/blob/main/docs/LoaderDriverInterface.md
// https://docs.vulkan.org/spec/latest/chapters/devsandqueues.html
#import "Cuprum.h"
#include <dlfcn.h>
#include <os/log.h>
#include <unistd.h>

#define CU_VK(name) PFN_##name name;
#include "CuprumVulkan.inc"
#undef CU_VK

uint32_t (*vn_macos_device_memory_res_id)(VkDevice, VkDeviceMemory);
int (*vn_macos_import_surface)(VkDevice, uint32_t, uint64_t[7]);
void (*vn_macos_cancel_import)(VkDevice, int);
VkResult (*vn_macos_wait_for_fence_timed)(VkDevice, VkFence, uint64_t *, uint64_t *);

@implementation CuprumMTLDevice (Venus)

- (BOOL)selectGPU {
    uint32_t count = 0;
    if (vkEnumeratePhysicalDevices(instance, &count, NULL) != VK_SUCCESS || !count)
        return NO;
    VkPhysicalDevice *devices = calloc(count, sizeof(*devices));
    if (!devices)
        return NO;
    if (vkEnumeratePhysicalDevices(instance, &count, devices) == VK_SUCCESS) {
        for (uint32_t i = 0; i < count; i++) {
            vkGetPhysicalDeviceProperties(devices[i], &properties);
            if (properties.deviceType == VK_PHYSICAL_DEVICE_TYPE_CPU ||
                properties.apiVersion < VK_API_VERSION_1_3)
                continue;
            uint32_t n = 0;
            vkGetPhysicalDeviceQueueFamilyProperties(devices[i], &n, NULL);
            VkQueueFamilyProperties *families = calloc(n, sizeof(*families));
            if (!families)
                continue;
            vkGetPhysicalDeviceQueueFamilyProperties(devices[i], &n, families);
            VkQueueFlags flags = VK_QUEUE_GRAPHICS_BIT | VK_QUEUE_COMPUTE_BIT;
            for (family = 0; family < n; family++) {
                if ((families[family].queueFlags & flags) == flags && families[family].queueCount) {
                    physical = devices[i];
                    break;
                }
            }
            free(families);
            if (physical)
                break;
        }
    }
    free(devices);
    if (!physical)
        return NO;
    vkGetPhysicalDeviceMemoryProperties(physical, &memory);
    VkMemoryPropertyFlags required =
        VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    for (uint32_t i = 0; i < memory.memoryTypeCount; ++i)
        if ((memory.memoryTypes[i].propertyFlags & required) == required)
            return YES;
    return NO;
}

- (BOOL)createGPU {
    VkPhysicalDeviceVulkan13Features latest = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES};
    VkPhysicalDeviceVulkan12Features middle = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, .pNext = &latest};
    VkPhysicalDeviceVulkan11Features base = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES, .pNext = &middle};
    VkPhysicalDeviceFeatures2 available = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2,
                                           .pNext = &base};
    vkGetPhysicalDeviceFeatures2(physical, &available);
    if (!latest.dynamicRendering)
        return NO;
    deviceAddress = middle.bufferDeviceAddress;
    const float priority = 1;
    VkDeviceQueueCreateInfo request = {.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
                                       .queueFamilyIndex = family,
                                       .queueCount = 1,
                                       .pQueuePriorities = &priority};
    VkDeviceCreateInfo info = {.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
                               .pNext = &available,
                               .queueCreateInfoCount = 1,
                               .pQueueCreateInfos = &request};
    const char *extensions[] = {VK_KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME,
                                VK_EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME};
    if (vn_macos_import_surface && vn_macos_cancel_import &&
        !access("/Library/GPUBundles/CuprumMetal-share", F_OK)) {
        info.enabledExtensionCount = 2;
        info.ppEnabledExtensionNames = extensions;
    }
    VkResult result = vkCreateDevice(physical, &info, NULL, &vk);
    if (result == VK_ERROR_EXTENSION_NOT_PRESENT && info.enabledExtensionCount) {
        info.enabledExtensionCount = 0;
        result = vkCreateDevice(physical, &info, NULL, &vk);
    }
    if (result != VK_SUCCESS) {
        os_log_error(OS_LOG_DEFAULT, "CuprumMetal: vkCreateDevice failed: %d", result);
        return NO;
    }
    shareSurfaces = info.enabledExtensionCount != 0;
    vkGetDeviceQueue(vk, family, 0, &queue);
    return YES;
}

- (BOOL)startVenus {
    if (access("/Library/GPUBundles/CuprumMetal-fencefeedback", F_OK))
        setenv("VN_PERF", "no_fence_feedback", 0);
    NSInteger idle = [NSString stringWithContentsOfFile:@"/Library/GPUBundles/CuprumMetal-ringidle"
                                               encoding:NSUTF8StringEncoding
                                                  error:nil]
                         .integerValue;
    if (idle >= 100 && idle <= 100000)
        setenv("CUPRUM_RING_IDLE_US", @(idle).stringValue.UTF8String, 0);
    NSString *path = CUResourcePath(@"libvulkan_virtio.dylib");
    if (!path)
        return NO;
    void *icd = dlopen(path.fileSystemRepresentation, RTLD_LOCAL | RTLD_NOW);
    if (!icd) {
        os_log_error(OS_LOG_DEFAULT, "CuprumMetal: ICD: %{public}s", dlerror());
        return NO;
    }
    PFN_vkGetInstanceProcAddr lookup = dlsym(icd, "vk_icdGetInstanceProcAddr");
    VkResult (*negotiate)(uint32_t *) = dlsym(icd, "vk_icdNegotiateLoaderICDInterfaceVersion");
    uint32_t version = 5;
    if (!lookup || !negotiate || negotiate(&version) != VK_SUCCESS)
        return NO;
    vn_macos_device_memory_res_id = dlsym(icd, "vn_macos_device_memory_res_id");
    vn_macos_import_surface = dlsym(icd, "vn_macos_import_surface");
    vn_macos_cancel_import = dlsym(icd, "vn_macos_cancel_import");
    vn_macos_wait_for_fence_timed = dlsym(icd, "vn_macos_wait_for_fence_timed");
    if (!vn_macos_device_memory_res_id)
        return NO;
    PFN_vkCreateInstance create = (PFN_vkCreateInstance)lookup(NULL, "vkCreateInstance");
    VkApplicationInfo app = {.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
                             .pApplicationName = getprogname(),
                             .pEngineName = "CuprumMetal",
                             .apiVersion = VK_API_VERSION_1_3};
    VkInstanceCreateInfo info = {.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
                                 .pApplicationInfo = &app};
    if (!create || create(&info, NULL, &instance) != VK_SUCCESS)
        return NO;
    const char *missing = NULL;
#define CU_VK(name)                                                                                \
    name = (PFN_##name)lookup(instance, #name);                                                    \
    if (!name)                                                                                     \
        missing = #name;
#include "CuprumVulkan.inc"
#undef CU_VK
    void (*skipCPU)(VkInstance) = dlsym(icd, "vn_macos_skip_cpu_devices");
    if (skipCPU)
        skipCPU(instance);
    if (missing)
        os_log_error(OS_LOG_DEFAULT, "CuprumMetal: ICD lacks %{public}s", missing);
    else if ([self selectGPU] && [self createGPU])
        return YES;
    if (vkDestroyInstance)
        vkDestroyInstance(instance, NULL);
    instance = VK_NULL_HANDLE;
    return NO;
}
@end
