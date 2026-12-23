// SPDX-License-Identifier: GPL-3.0-only
// https://docs.vulkan.org/spec/latest/chapters/memory.html#memory-external
#import "Texture.h"
#include "VirtioGPUUserAPI.h"
#include <unistd.h>

@implementation CUTexture (Share)
- (BOOL)tryShareImage:(VkImageCreateInfo)info {
    if (IOSurfaceGetPlaneCount(surface) || info.imageType != VK_IMAGE_TYPE_2D ||
        info.extent.width != IOSurfaceGetWidth(surface) ||
        info.extent.height != IOSurfaceGetHeight(surface))
        return NO;

    VkExternalMemoryHandleTypeFlagBits handle = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT;
    VkExternalMemoryImageCreateInfo external = {
        .sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO, .handleTypes = handle};
    info.pNext = &external;
    VkImage candidate;
    if (vkCreateImage(gpu->vk, &info, NULL, &candidate) != VK_SUCCESS)
        return NO;
    VkMemoryRequirements req;
    vkGetImageMemoryRequirements(gpu->vk, candidate, &req);
    uint32_t type = 0;
    while (type < gpu->memory.memoryTypeCount &&
           (!(req.memoryTypeBits & (1u << type)) ||
            !(gpu->memory.memoryTypes[type].propertyFlags & VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)))
        type++;
    if (type == gpu->memory.memoryTypeCount) {
        vkDestroyImage(gpu->vk, candidate, NULL);
        return NO;
    }

    uint32_t sid = IOSurfaceGetID(surface);
    uint64_t descriptor[8] = {sid,
                              0,
                              req.size,
                              info.format,
                              info.extent.width,
                              info.extent.height,
                              info.usage,
                              info.flags | ((uint64_t)info.tiling << 31)};
    uint64_t remote[7] = {0};
    int fd = vn_macos_import_surface(gpu->vk, sid, remote);
    VkMemoryDedicatedAllocateInfo dedicated = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO, .image = candidate};
    VkImportMemoryFdInfoKHR import = {.sType = VK_STRUCTURE_TYPE_IMPORT_MEMORY_FD_INFO_KHR,
                                      .pNext = &dedicated,
                                      .handleType = handle,
                                      .fd = fd};
    VkExportMemoryAllocateInfo export = {.sType = VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO,
                                         .pNext = &dedicated,
                                         .handleTypes = handle};
    VkMemoryAllocateInfo request = {.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                                    .pNext = fd < 0 ? (void *)&export : (void *)&import,
                                    .allocationSize = req.size,
                                    .memoryTypeIndex = type};
    VkDeviceMemory storage = VK_NULL_HANDLE;
    // Do not trust the other task's layout, allocation size or usage flags.
    if (fd >= 0 && (!remote[0] || memcmp(descriptor + 2, remote + 1, 6 * sizeof(uint64_t))))
        goto fail;
    if (vkAllocateMemory(gpu->vk, &request, NULL, &storage) != VK_SUCCESS) {
        storage = VK_NULL_HANDLE;
        goto fail;
    }
    BOOL imported = fd >= 0;
    fd = -1; // Vulkan owns the descriptor after a successful import.
    if (vkBindImageMemory(gpu->vk, candidate, storage, 0) != VK_SUCCESS)
        goto fail;
    if (!imported) {
        descriptor[1] = vn_macos_device_memory_res_id(gpu->vk, storage);
        if (!descriptor[1] || IOServiceOpen(gpu->accelerator, mach_task_self(), kVGUCAccelType,
                                            &shareConnection) != KERN_SUCCESS) {
            shareConnection = IO_OBJECT_NULL;
            goto fail;
        }
        if (IOConnectCallScalarMethod(shareConnection, kVGUCShareSurface, descriptor, 8, NULL,
                                      NULL) != KERN_SUCCESS) {
            IOServiceClose(shareConnection);
            shareConnection = IO_OBJECT_NULL;
            goto fail;
        }
    }
    self.allocatedSize = req.size;
    image = candidate;
    memory = storage;
    shared = YES;
    return YES;
fail:
    if (fd >= 0) {
        vn_macos_cancel_import(gpu->vk, fd);
        close(fd);
    }
    vkDestroyImage(gpu->vk, candidate, NULL);
    if (storage)
        vkFreeMemory(gpu->vk, storage, NULL);
    return NO;
}

- (void)unshareImage {
    uint64_t clear[8] = {IOSurfaceGetID(surface)};
    IOConnectCallScalarMethod(shareConnection, kVGUCShareSurface, clear, 8, NULL, NULL);
    IOServiceClose(shareConnection);
    shareConnection = IO_OBJECT_NULL;
}
@end
