// SPDX-License-Identifier: GPL-3.0-only
// Metal entry point and feature profiles:
// https://github.com/nullmoth/nvidia-macos-driver/blob/9b26f2568be635f99f492371d9d409112d43a1a7/plugin/NVMTLDevice.m
#import "Cuprum.h"
#include "VirtioGPUUserAPI.h"
#include <dlfcn.h>
#include <objc/runtime.h>
#include <os/log.h>
#include <sys/utsname.h>

static CUDevice *current;

CUDevice *CUGetDevice(void) { return current; }

NSString *CUResourcePath(NSString *filename) {
    Dl_info location;
    if (!dladdr((void *)CUResourcePath, &location))
        return nil;
    NSString *contents =
        @(location.dli_fname).stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    return [[contents stringByAppendingPathComponent:@"Resources"]
        stringByAppendingPathComponent:filename];
}

// Old clients see macOS 10.16 across multiple releases. Use the kernel version instead.
int CUDarwinVersion(void) {
    static int version;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      struct utsname system;
      if (!uname(&system))
          version = atoi(system.release);
    });
    return version;
}

static BOOL acceptsClient(io_service_t port) {
    NSString *client = @(getprogname());
    NSString *policy =
        [NSString stringWithContentsOfFile:@"/Library/GPUBundles/CuprumMetal-allow.txt"
                                  encoding:NSUTF8StringEncoding
                                     error:nil];
    NSArray *rules =
        [policy componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    BOOL denied = [rules containsObject:[@"-" stringByAppendingString:client]];
    if ([client isEqualToString:@"WindowServer"]) {
        id allowed = CFBridgingRelease(IORegistryEntryCreateCFProperty(
            port, CFSTR("CuprumGPUWindowServer"), kCFAllocatorDefault, 0));
        return !denied && [allowed isEqual:@YES];
    }
    if ([client isEqualToString:@"cuprum-probe"] || [client isEqualToString:@"mtlprobe"] ||
        [NSProcessInfo.processInfo.environment[@"CUPRUM_ENABLE"] isEqualToString:@"1"])
        return YES;
    if (denied)
        return NO;
    if ([rules containsObject:client] || [rules containsObject:@"*"])
        return YES;
    if ([rules containsObject:@"apps-off"])
        return NO;
    if ([client hasPrefix:@"com.apple.WebKit.GPU"] ||
        ([client isEqualToString:@"com.apple.WebKit.WebContent"] && CUDarwinVersion() <= 22))
        return YES;
    NSArray *services = @[
        @"CursorUIViewService", @"SecurityAgent", @"loginwindow", @"iconservicesagent",
        @"mediaanalysisd", @"avconferenced"
    ];
    if ([services containsObject:client])
        return ![rules containsObject:@"services-off"];
    // On Tahoe, Metal asserts when the account helper converts the default HEIF picture.
    if ([client isEqualToString:@"mbsystemadministration"] && CUDarwinVersion() == 25)
        return NO;
    NSString *path = NSBundle.mainBundle.bundlePath;
    return [path containsString:@".app/"] || [path.pathExtension isEqualToString:@"app"] ||
           [path.pathExtension isEqualToString:@"appex"];
}

@implementation CuprumMTLDevice
+ (void)load {
    Protocol *deviceSPI = objc_getProtocol("MTLDeviceSPI");
    if (deviceSPI)
        class_addProtocol(self, deviceSPI);
}

+ (instancetype)sharedDevice {
    return current;
}

- (instancetype)initWithAcceleratorPort:(mach_port_t)port {
    if (!port || !IOObjectConformsTo(port, kVGUCAccelClass) || !acceptsClient(port)) {
        // Metal's dealloc requires dispatch objects that only its initialiser creates.
        (void)CFBridgingRetain(self);
        return nil;
    }
    self = [super initWithAcceleratorPort:port];
    if (!self)
        return nil;
    @synchronized(CuprumMTLDevice.class) {
        if (current)
            return current;
        accelerator = port;
        queueLock = [NSRecursiveLock new];
        if (![self startVenus]) {
            os_log_error(OS_LOG_DEFAULT, "CuprumMetal: Venus initialisation failed for %{public}s",
                         getprogname());
            return nil;
        }
        @try {
            if ([self respondsToSelector:@selector(initLimits)])
                [self initLimits];
        } @catch (NSException *failure) {
            os_log_error(OS_LOG_DEFAULT, "CuprumMetal: Metal limits: %{public}@", failure.name);
            vkDestroyDevice(vk, NULL);
            vkDestroyInstance(instance, NULL);
            return nil;
        }
        current = self;
    }
    // Catalina to Sonoma consult CoreGraphics after enumerating devices.
    if (CUDarwinVersion() >= 19 && CUDarwinVersion() <= 23 &&
        !dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
                RTLD_LAZY | RTLD_LOCAL))
        os_log_error(OS_LOG_DEFAULT, "CuprumMetal: CoreGraphics: %{public}s", dlerror());
    os_log(OS_LOG_DEFAULT, "CuprumMetal: %{public}s using %{public}s", getprogname(),
           properties.deviceName);
    return self;
}

- (NSString *)name {
    return [NSString stringWithFormat:@"%s (CuprumMetal)", properties.deviceName];
}
- (NSString *)vendorName {
    switch (properties.vendorID) {
    case 0x8086:
        return @"Intel";
    case 0x10de:
        return @"NVIDIA";
    case 0x1002:
        return @"AMD";
    default:
        return @"Virtio";
    }
}
- (NSUInteger)featureProfile {
    return CUDarwinVersion() >= 22 ? 10002 : 10001;
}
- (BOOL)supportsFamily:(MTLGPUFamily)gpuFamily {
    return gpuFamily == MTLGPUFamilyMac1 || gpuFamily == MTLGPUFamilyMac2 ||
           (gpuFamily >= MTLGPUFamilyCommon1 && gpuFamily <= MTLGPUFamilyCommon3) ||
           (CUDarwinVersion() >= 22 && gpuFamily == MTLGPUFamilyMetal3);
}
- (BOOL)supportsFeatureSet:(MTLFeatureSet)set {
    return set >= MTLFeatureSet_macOS_GPUFamily1_v1 && set <= MTLFeatureSet_macOS_GPUFamily2_v1;
}
- (BOOL)supportsTextureSampleCount:(NSUInteger)n {
    return n && !(n & (n - 1)) &&
           (n & properties.limits.framebufferColorSampleCounts &
            properties.limits.framebufferDepthSampleCounts);
}
- (BOOL)supportsSampleCount:(NSUInteger)n {
    return [self supportsTextureSampleCount:n];
}
- (MTLSize)maxThreadsPerThreadgroup {
    const uint32_t *sizes = properties.limits.maxComputeWorkGroupSize;
    return MTLSizeMake(sizes[0], sizes[1], sizes[2]);
}
- (NSUInteger)maxBufferLength {
    return properties.limits.maxStorageBufferRange;
}
- (NSUInteger)minimumLinearTextureAlignmentForPixelFormat:(MTLPixelFormat)format {
    return 256;
}
- (NSUInteger)minimumTextureBufferAlignmentForPixelFormat:(MTLPixelFormat)format {
    return 256;
}
- (BOOL)isDepth24Stencil8PixelFormatSupported {
    return YES;
}
- (BOOL)supportsTileShaders {
    return NO;
}
- (BOOL)supportsMemorylessRenderTargets {
    return NO;
}
- (BOOL)isFramebufferReadSupported {
    return NO;
}
- (BOOL)supportsRasterOrderGroups {
    return NO;
}
- (BOOL)areRasterOrderGroupsSupported {
    return NO;
}
- (BOOL)supportsSIMDShuffleAndFill {
    return NO;
}
- (BOOL)supportsYCBCRFormats12 {
    return NO;
}
- (BOOL)supportsYCBCRPackedFormats12 {
    return NO;
}
- (NSUInteger)getTimestampFrequency {
    return NSEC_PER_SEC;
}
- (NSUInteger)doubleFPConfig {
    return 0;
}
- (NSUInteger)halfFPConfig {
    return 0;
}
- (NSUInteger)singleFPConfig {
    return 0;
}
- (BOOL)metalAssertionsEnabled {
    return NO;
}
- (void)setMetalAssertionsEnabled:(BOOL)enabled {
}
- (NSUInteger)resourcePatchingTypeForResourceType:(NSUInteger)type {
    return 0;
}
- (void)reserveResourceIndicesForResourceType:(NSUInteger)type
                                      indices:(NSUInteger *)indices
                                   indexCount:(NSUInteger)count {
}
- (void)receive:(id)notification {
}
@end
