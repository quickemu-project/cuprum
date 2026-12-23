// SPDX-License-Identifier: GPL-3.0-only
#pragma once

#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>

#define VK_NO_PROTOTYPES
#include <vulkan/vulkan_core.h>

#define CU_VK(name) extern PFN_##name name;
#include "CuprumVulkan.inc"
#undef CU_VK

extern uint32_t (*vn_macos_device_memory_res_id)(VkDevice, VkDeviceMemory);
extern int (*vn_macos_import_surface)(VkDevice, uint32_t, uint64_t[7]);
extern void (*vn_macos_cancel_import)(VkDevice, int);
extern VkResult (*vn_macos_wait_for_fence_timed)(VkDevice, VkFence, uint64_t *, uint64_t *);

@interface MTLIOAccelDevice : NSObject <MTLDevice>
- (instancetype)initWithAcceleratorPort:(mach_port_t)port;
- (void)initLimits;
@end

@interface CuprumMTLDevice : MTLIOAccelDevice <MTLDevice> {
  @public
    io_service_t accelerator;
    VkInstance instance;
    VkPhysicalDevice physical;
    VkPhysicalDeviceProperties properties;
    VkPhysicalDeviceMemoryProperties memory;
    BOOL deviceAddress;
    BOOL shareSurfaces;
    VkDevice vk;
    VkQueue queue;
    uint32_t family;
    NSRecursiveLock *queueLock;
}
+ (instancetype)sharedDevice;
@end

@interface CuprumMTLDevice (Venus)
- (BOOL)startVenus;
@end

@compatibility_alias CUDevice CuprumMTLDevice;
CUDevice *CUGetDevice(void);
int CUDarwinVersion(void);
NSString *CUResourcePath(NSString *filename);
NSData *CUCompileGL(NSData *ir, NSData *pluginData, NSData **pluginReturn);
