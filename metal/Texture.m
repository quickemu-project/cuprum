// SPDX-License-Identifier: GPL-3.0-only
#import "Texture.h"
#include <mach/mach.h>
#include <smmintrin.h>
#include <signal.h>
#include <unistd.h>

typedef struct {
    VkFormat format;
    unsigned bytes;
} Pixel;

static Pixel pixel(MTLPixelFormat p) {
#define MAP(m, v, n) [MTLPixelFormat##m] = { VK_FORMAT_##v, n }
    static const Pixel formats[] = {MAP(A8Unorm, R8_UNORM, 1),
                                    MAP(R8Unorm, R8_UNORM, 1),
                                    MAP(R8Snorm, R8_SNORM, 1),
                                    MAP(R8Uint, R8_UINT, 1),
                                    MAP(R8Sint, R8_SINT, 1),
                                    MAP(RG8Unorm, R8G8_UNORM, 2),
                                    MAP(RG8Snorm, R8G8_SNORM, 2),
                                    MAP(RG8Uint, R8G8_UINT, 2),
                                    MAP(RG8Sint, R8G8_SINT, 2),
                                    MAP(RGBA8Unorm, R8G8B8A8_UNORM, 4),
                                    MAP(RGBA8Snorm, R8G8B8A8_SNORM, 4),
                                    MAP(RGBA8Uint, R8G8B8A8_UINT, 4),
                                    MAP(RGBA8Sint, R8G8B8A8_SINT, 4),
                                    MAP(RGBA8Unorm_sRGB, R8G8B8A8_SRGB, 4),
                                    MAP(BGRA8Unorm, B8G8R8A8_UNORM, 4),
                                    MAP(BGRA8Unorm_sRGB, B8G8R8A8_SRGB, 4),
                                    MAP(R16Unorm, R16_UNORM, 2),
                                    MAP(R16Snorm, R16_SNORM, 2),
                                    MAP(R16Uint, R16_UINT, 2),
                                    MAP(R16Sint, R16_SINT, 2),
                                    MAP(R16Float, R16_SFLOAT, 2),
                                    MAP(RG16Unorm, R16G16_UNORM, 4),
                                    MAP(RG16Snorm, R16G16_SNORM, 4),
                                    MAP(RG16Uint, R16G16_UINT, 4),
                                    MAP(RG16Sint, R16G16_SINT, 4),
                                    MAP(RG16Float, R16G16_SFLOAT, 4),
                                    MAP(RGBA16Unorm, R16G16B16A16_UNORM, 8),
                                    MAP(RGBA16Snorm, R16G16B16A16_SNORM, 8),
                                    MAP(RGBA16Uint, R16G16B16A16_UINT, 8),
                                    MAP(RGBA16Sint, R16G16B16A16_SINT, 8),
                                    MAP(RGBA16Float, R16G16B16A16_SFLOAT, 8),
                                    MAP(R32Uint, R32_UINT, 4),
                                    MAP(R32Sint, R32_SINT, 4),
                                    MAP(R32Float, R32_SFLOAT, 4),
                                    MAP(RG32Uint, R32G32_UINT, 8),
                                    MAP(RG32Sint, R32G32_SINT, 8),
                                    MAP(RG32Float, R32G32_SFLOAT, 8),
                                    MAP(RGBA32Uint, R32G32B32A32_UINT, 16),
                                    MAP(RGBA32Sint, R32G32B32A32_SINT, 16),
                                    MAP(RGBA32Float, R32G32B32A32_SFLOAT, 16),
                                    MAP(RGB10A2Unorm, A2B10G10R10_UNORM_PACK32, 4),
                                    MAP(BGR10A2Unorm, A2R10G10B10_UNORM_PACK32, 4),
                                    MAP(RGB10A2Uint, A2B10G10R10_UINT_PACK32, 4),
                                    MAP(RG11B10Float, B10G11R11_UFLOAT_PACK32, 4),
                                    MAP(RGB9E5Float, E5B9G9R9_UFLOAT_PACK32, 4),
                                    MAP(BC1_RGBA, BC1_RGBA_UNORM_BLOCK, 8),
                                    MAP(BC1_RGBA_sRGB, BC1_RGBA_SRGB_BLOCK, 8),
                                    MAP(BC2_RGBA, BC2_UNORM_BLOCK, 16),
                                    MAP(BC2_RGBA_sRGB, BC2_SRGB_BLOCK, 16),
                                    MAP(BC3_RGBA, BC3_UNORM_BLOCK, 16),
                                    MAP(BC3_RGBA_sRGB, BC3_SRGB_BLOCK, 16),
                                    MAP(BC4_RUnorm, BC4_UNORM_BLOCK, 8),
                                    MAP(BC4_RSnorm, BC4_SNORM_BLOCK, 8),
                                    MAP(BC5_RGUnorm, BC5_UNORM_BLOCK, 16),
                                    MAP(BC5_RGSnorm, BC5_SNORM_BLOCK, 16),
                                    MAP(BC6H_RGBFloat, BC6H_SFLOAT_BLOCK, 16),
                                    MAP(BC6H_RGBUfloat, BC6H_UFLOAT_BLOCK, 16),
                                    MAP(BC7_RGBAUnorm, BC7_UNORM_BLOCK, 16),
                                    MAP(BC7_RGBAUnorm_sRGB, BC7_SRGB_BLOCK, 16),
                                    MAP(Depth16Unorm, D16_UNORM, 2),
                                    MAP(Depth32Float, D32_SFLOAT_S8_UINT, 4),
                                    MAP(Stencil8, D32_SFLOAT_S8_UINT, 1),
                                    MAP(Depth24Unorm_Stencil8, D32_SFLOAT_S8_UINT, 4),
                                    MAP(Depth32Float_Stencil8, D32_SFLOAT_S8_UINT, 8),
                                    MAP(X32_Stencil8, D32_SFLOAT_S8_UINT, 1),
                                    MAP(X24_Stencil8, D32_SFLOAT_S8_UINT, 1)};
#undef MAP
    return p < sizeof(formats) / sizeof(*formats) ? formats[p] : (Pixel){0};
}

VkFormat CUFormat(MTLPixelFormat p) { return pixel(p).format; }

VkImageAspectFlags CUAspect(MTLPixelFormat p) {
    switch (p) {
    case MTLPixelFormatDepth16Unorm:
    case MTLPixelFormatDepth32Float:
        return VK_IMAGE_ASPECT_DEPTH_BIT;
    case MTLPixelFormatStencil8:
    case MTLPixelFormatX24_Stencil8:
    case MTLPixelFormatX32_Stencil8:
        return VK_IMAGE_ASPECT_STENCIL_BIT;
    case MTLPixelFormatDepth24Unorm_Stencil8:
    case MTLPixelFormatDepth32Float_Stencil8:
        return VK_IMAGE_ASPECT_DEPTH_BIT | VK_IMAGE_ASPECT_STENCIL_BIT;
    default:
        return VK_IMAGE_ASPECT_COLOR_BIT;
    }
}

static BOOL allocate(CUDevice *gpu, VkMemoryRequirements req, BOOL *uncached, VkDeviceMemory *out) {
    VkMemoryPropertyFlags need =
        uncached ? VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT : 0;
    uint32_t best = UINT32_MAX;
    for (uint32_t i = 0; i < gpu->memory.memoryTypeCount; ++i) {
        VkMemoryPropertyFlags flags = gpu->memory.memoryTypes[i].propertyFlags;
        if (!(req.memoryTypeBits & (1u << i)) || (flags & need) != need)
            continue;
        best = i;
        if (uncached ? !(flags & VK_MEMORY_PROPERTY_HOST_CACHED_BIT)
                     : (flags & VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT))
            break;
    }
    VkMemoryAllocateFlagsInfo address = {.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_FLAGS_INFO,
                                         .flags = VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT};
    VkMemoryAllocateInfo info = {.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                                 .allocationSize = req.size,
                                 .memoryTypeIndex = best,
                                 .pNext = uncached && gpu->deviceAddress ? &address : NULL};
    if (best == UINT32_MAX || vkAllocateMemory(gpu->vk, &info, NULL, out) != VK_SUCCESS)
        return NO;
    if (uncached)
        *uncached =
            !(gpu->memory.memoryTypes[best].propertyFlags & VK_MEMORY_PROPERTY_HOST_CACHED_BIT);
    return YES;
}

// MOVNTDQA avoids slow scalar reads from write-combined Venus mappings.
__attribute__((target("sse4.1"))) static void streamRow(void *dst, void *src, size_t bytes) {
    size_t i = 0;
    for (; bytes - i >= 64; i += 64) {
        for (unsigned j = 0; j < 64; j += 16) {
            __m128i data = _mm_stream_load_si128((__m128i *)(src + i + j));
            _mm_storeu_si128((__m128i *)(dst + i + j), data);
        }
    }
    memcpy(dst + i, src + i, bytes - i);
}

@implementation CUResource {
    BOOL aliasable;
    MTLPurgeableState purgeable;
}
- (instancetype)init {
    if ((self = [super init])) {
        uses = dispatch_group_create();
        purgeable = MTLPurgeableStateNonVolatile;
    }
    return self;
}
- (id<MTLDevice>)device {
    return gpu;
}
- (MTLResourceOptions)resourceOptions {
    return options;
}
- (MTLStorageMode)storageMode {
    return (options & MTLResourceStorageModeMask) >> MTLResourceStorageModeShift;
}
- (MTLCPUCacheMode)cpuCacheMode {
    return options & MTLResourceCPUCacheModeMask;
}
- (MTLHazardTrackingMode)hazardTrackingMode {
    return (options & MTLResourceHazardTrackingModeMask) >> MTLResourceHazardTrackingModeShift
               ?: MTLHazardTrackingModeTracked;
}
- (BOOL)isAliasable {
    return aliasable;
}
- (void)makeAliasable {
    aliasable = YES;
}
- (MTLPurgeableState)setPurgeableState:(MTLPurgeableState)state {
    MTLPurgeableState old = purgeable;
    if (state != MTLPurgeableStateKeepCurrent)
        purgeable = state;
    return old;
}
- (kern_return_t)setOwnerWithIdentity:(task_id_token_t)token {
    return KERN_SUCCESS;
}
- (BOOL)isComplete {
    return dispatch_group_wait(uses, DISPATCH_TIME_NOW) == 0;
}
- (BOOL)isWriteComplete {
    return self.isComplete;
}
- (void)waitUntilComplete {
    dispatch_group_wait(uses, DISPATCH_TIME_FOREVER);
}
- (void)beginUse:(BOOL)writing {
    dispatch_group_enter(uses);
}
- (void)endUse:(BOOL)writing {
    dispatch_group_leave(uses);
}
- (BOOL)prepare:(VkCommandBuffer)cmd {
    return YES;
}
- (void)abortPrepare:(VkCommandBuffer)cmd {
}
- (void)writeBack:(VkCommandBuffer)cmd {
}
- (BOOL)finishWrite {
    return YES;
}
@end

@interface CUTexture ()
@property(strong) MTLTextureDescriptor *desc;
@property(strong) CUTexture *parent;
@property(strong) CUBuffer *backing;
@property uint64_t argumentID;
@property NSUInteger bufferBytesPerRow, bufferOffset, iosurfacePlane;
- (BOOL)createImage:(IOSurfaceRef)s plane:(NSUInteger)plane;
- (BOOL)createViews;
@end

static BOOL fits(NSUInteger limit, NSUInteger offset, NSUInteger length) {
    return length && offset < limit && length <= limit - offset;
}

// Argument bytes can be copied. Resolve opaque IDs without retaining the textures.
// https://developer.apple.com/documentation/metal/mtlargumentencoder
static NSMapTable<NSNumber *, CUTexture *> *argumentTextures;

@implementation CUBuffer
// The app can release its memory before the GPU work runs. Map the same pages again, so that they
// stay valid for the lifetime of the buffer.
- (void)wrap:(void *)bytes deallocator:(void (^)(void *, NSUInteger))release {
    external = pages = bytes;
    releaseBytes = [release copy];
    vm_address_t start = trunc_page((vm_address_t)bytes), alias = 0;
    vm_size_t size = round_page((vm_address_t)bytes + _length) - start;
    vm_prot_t current, maximum;
    if (bytes && vm_remap(mach_task_self(), &alias, size, 0, VM_FLAGS_ANYWHERE, mach_task_self(),
                          start, FALSE, &current, &maximum, VM_INHERIT_NONE) == KERN_SUCCESS)
        pages = (char *)alias + ((vm_address_t)bytes - start);
}
- (instancetype)initStandinWithDevice:(id<MTLDevice>)device
                          bytesNoCopy:(void *)bytes
                               length:(NSUInteger)length
                          deallocator:(void (^)(void *, NSUInteger))release {
    // QuartzCore can supply an empty stand-in. Vulkan still needs non-zero storage.
    self = (CUBuffer *)[device newBufferWithLength:length ?: 4
                                           options:MTLResourceStorageModeShared];
    if (self) {
        self.length = length;
        [self wrap:bytes deallocator:release];
        if (bytes)
            memcpy(mapped, bytes, length);
        else
            memset(mapped, 0, length);
    }
    return self;
}
- (void *)contents {
    return external ?: mapped;
}
- (void)setArgumentTexture:(CUTexture *)texture atOffset:(NSUInteger)offset {
    if (!fits(_length, offset, sizeof(uint64_t)))
        return;
    static uint64_t nextID;
    @synchronized(CUTexture.class) {
        if (texture && !texture.argumentID) {
            if (!argumentTextures)
                argumentTextures = [NSMapTable strongToWeakObjectsMapTable];
            texture.argumentID = ++nextID;
            [argumentTextures setObject:texture forKey:@(texture.argumentID)];
        }
        uint64_t identifier = texture.argumentID;
        memcpy((pages ?: mapped) + offset, &identifier, sizeof(identifier));
    }
}
- (CUTexture *)argumentTextureAtOffset:(NSUInteger)offset {
    uint64_t identifier;
    if (!fits(_length, offset, sizeof(identifier)))
        return nil;
    @synchronized(CUTexture.class) {
        memcpy(&identifier, (pages ?: mapped) + offset, sizeof(identifier));
        return [argumentTextures objectForKey:@(identifier)];
    }
}
- (uint64_t)gpuAddress {
    VkBufferDeviceAddressInfo info = {.sType = VK_STRUCTURE_TYPE_BUFFER_DEVICE_ADDRESS_INFO,
                                      .buffer = buffer};
    return gpu->deviceAddress ? vkGetBufferDeviceAddress(gpu->vk, &info) : 0;
}
- (void)didModifyRange:(NSRange)range {
    if (external && fits(self.length, range.location, range.length))
        memcpy(mapped + range.location, pages + range.location, range.length);
}
- (void)addDebugMarker:(NSString *)name range:(NSRange)range {
}
- (void)removeAllDebugMarkers {
}
- (BOOL)prepare:(VkCommandBuffer)cmd {
    if (external)
        memcpy(mapped, pages, self.length);
    return YES;
}
- (BOOL)finishWrite {
    if (external)
        memcpy(pages, mapped, self.length);
    return YES;
}
- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)d
                                    offset:(NSUInteger)offset
                               bytesPerRow:(NSUInteger)row {
    NSUInteger b = pixel(d.pixelFormat).bytes;
    if (!b || !d.width || !d.height || d.depth != 1 || d.mipmapLevelCount != 1 ||
        d.arrayLength != 1 || d.sampleCount != 1 || row % b || offset % b || row / b > UINT32_MAX ||
        d.width > self.length / b || offset > self.length || row < d.width * b ||
        d.width * b > self.length - offset ||
        d.height - 1 > (self.length - offset - d.width * b) / row ||
        CUAspect(d.pixelFormat) != VK_IMAGE_ASPECT_COLOR_BIT)
        return nil;
    CUTexture *t = (CUTexture *)[gpu newTextureWithDescriptor:d];
    if (!t || t->blockSize != 1 || t->layers != 1)
        return nil;
    t.backing = self;
    t.bufferOffset = offset;
    t.bufferBytesPerRow = row;
    t->uses = uses;
    t.protectionOptions = self.protectionOptions;
    t.responsibleProcess = self.responsibleProcess;
    return t;
}
- (id<MTLTexture>)newTiledTextureWithDescriptor:(MTLTextureDescriptor *)descriptor
                                         offset:(NSUInteger)offset
                                    bytesPerRow:(NSUInteger)stride {
    // Catalina passes the mip count of the whole texture for a single backed tile.
    // The offset and row pitch describe only the base level of this view.
    if (descriptor.textureType == MTLTextureType2D && descriptor.mipmapLevelCount > 1) {
        descriptor = [descriptor copy];
        descriptor.mipmapLevelCount = 1;
    }
    return [self newTextureWithDescriptor:descriptor offset:offset bytesPerRow:stride];
}
- (id<MTLTexture>)newLinearTextureWithDescriptor:(MTLTextureDescriptor *)descriptor
                                          offset:(NSUInteger)offset
                                     bytesPerRow:(NSUInteger)stride
                                   bytesPerImage:(NSUInteger)imageStride {
    return [self newTextureWithDescriptor:descriptor offset:offset bytesPerRow:stride];
}
- (void)dealloc {
    if (mapped && !allocation)
        vkUnmapMemory(gpu->vk, memory);
    if (buffer)
        vkDestroyBuffer(gpu->vk, buffer, NULL);
    if (memory && !allocation)
        vkFreeMemory(gpu->vk, memory, NULL);
    if (pages != external) {
        vm_address_t start = trunc_page((vm_address_t)pages);
        vm_deallocate(mach_task_self(), start, round_page((vm_address_t)pages + _length) - start);
    }
    if (releaseBytes)
        releaseBytes(external, _length);
}
@end

static VkImageViewType viewType(MTLTextureType type) {
    switch (type) {
    case MTLTextureType1D:
    case MTLTextureTypeTextureBuffer:
        return VK_IMAGE_VIEW_TYPE_1D;
    case MTLTextureType1DArray:
        return VK_IMAGE_VIEW_TYPE_1D_ARRAY;
    case MTLTextureType2DArray:
    case MTLTextureType2DMultisampleArray:
        return VK_IMAGE_VIEW_TYPE_2D_ARRAY;
    case MTLTextureTypeCube:
        return VK_IMAGE_VIEW_TYPE_CUBE;
    case MTLTextureTypeCubeArray:
        return VK_IMAGE_VIEW_TYPE_CUBE_ARRAY;
    case MTLTextureType3D:
        return VK_IMAGE_VIEW_TYPE_3D;
    default:
        return VK_IMAGE_VIEW_TYPE_2D;
    }
}

static BOOL cube(MTLTextureType type) {
    return type == MTLTextureTypeCube || type == MTLTextureTypeCubeArray;
}

// Different pixel formats can wrap the same plane, including a packed luma
// view whose texel dimensions differ from the original.
@interface CUPlane : NSObject {
  @public
    dispatch_group_t uses;
    NSUInteger pending;
}
@end
@implementation CUPlane
@end

@implementation CUTexture {
    BOOL initialised, firstTransition;
    CUPlane *planeState;
    uint32_t lastSeed;
    BOOL seeded;
    NSString *writerKey;
    NSMutableDictionary<NSNumber *, NSValue *> *subviews;
    CUBuffer *staging;
}
- (BOOL)createImage:(IOSurfaceRef)s plane:(NSUInteger)plane {
    MTLTextureDescriptor *d = _desc;
    Pixel p = pixel(d.pixelFormat);
    if (!p.bytes || !d.width || !d.height || !d.depth || !d.arrayLength || !d.mipmapLevelCount ||
        d.width > UINT32_MAX || d.height > UINT32_MAX || d.depth > UINT32_MAX ||
        d.arrayLength > UINT32_MAX / 6 || d.mipmapLevelCount > 32 || !d.sampleCount ||
        d.sampleCount > 64 || (d.sampleCount & (d.sampleCount - 1)))
        return NO;
    format = p.format;
    aspect = CUAspect(d.pixelFormat);
    blockBytes = p.bytes;
    blockSize = (d.pixelFormat >= MTLPixelFormatBC1_RGBA &&
                 d.pixelFormat <= MTLPixelFormatBC7_RGBAUnorm_sRGB)
                    ? 4
                    : 1;
    layers = d.arrayLength * (cube(d.textureType) ? 6 : 1);
    VkImageViewType v = viewType(d.textureType);
    VkImageType type = (v == VK_IMAGE_VIEW_TYPE_1D || v == VK_IMAGE_VIEW_TYPE_1D_ARRAY)
                           ? VK_IMAGE_TYPE_1D
                       : v == VK_IMAGE_VIEW_TYPE_3D ? VK_IMAGE_TYPE_3D
                                                    : VK_IMAGE_TYPE_2D;
    VkFormatProperties props;
    vkGetPhysicalDeviceFormatProperties(gpu->physical, format, &props);
    VkFormatFeatureFlags f = props.optimalTilingFeatures;
    VkImageUsageFlags usage = VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT |
                              VK_IMAGE_USAGE_SAMPLED_BIT;
    if (f & VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT)
        usage |= VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
    if (f & VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT)
        usage |= VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT;
    if ((f & VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT) && d.sampleCount == 1)
        usage |= VK_IMAGE_USAGE_STORAGE_BIT;
    VkImageCreateInfo info = {.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
                              .imageType = type,
                              .format = format,
                              .flags =
                                  VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT |
                                  (cube(d.textureType) ? VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT : 0),
                              .extent = {(uint32_t)d.width, (uint32_t)d.height, (uint32_t)d.depth},
                              .mipLevels = d.mipmapLevelCount,
                              .arrayLayers = layers,
                              .samples = (VkSampleCountFlagBits)d.sampleCount,
                              .usage = usage};
    if (s && ![self attachSurface:s plane:plane])
        return NO;
    if (surface && gpu->shareSurfaces && [self tryShareImage:info])
        return YES;
    if (vkCreateImage(gpu->vk, &info, NULL, &image) != VK_SUCCESS)
        return NO;
    VkMemoryRequirements req;
    vkGetImageMemoryRequirements(gpu->vk, image, &req);
    self.allocatedSize = req.size;
    return allocate(gpu, req, NULL, &memory) &&
           vkBindImageMemory(gpu->vk, image, memory, 0) == VK_SUCCESS;
}
- (BOOL)createViews {
    uint32_t fourcc = surface ? IOSurfaceGetPixelFormat(surface) : 0;
    lumaAlpha = (fourcc == 'LA08' && self.pixelFormat == MTLPixelFormatRG8Unorm) ||
                (fourcc == 'LA16' && (self.pixelFormat == MTLPixelFormatRG16Unorm ||
                                      self.pixelFormat == MTLPixelFormatRG16Float));
    VkImageViewCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        .image = image,
        .viewType = viewType(self.textureType),
        .format = format,
        .subresourceRange = {aspect, level, (uint32_t)self.mipmapLevelCount, slice, layers}};
    if (vkCreateImageView(gpu->vk, &info, NULL, &attachment) != VK_SUCCESS)
        return NO;
    if (aspect & VK_IMAGE_ASPECT_DEPTH_BIT)
        info.subresourceRange.aspectMask = VK_IMAGE_ASPECT_DEPTH_BIT;
    MTLTextureSwizzleChannels s = self.swizzle;
    VkComponentSwizzle map[] = {VK_COMPONENT_SWIZZLE_ZERO, VK_COMPONENT_SWIZZLE_ONE,
                                VK_COMPONENT_SWIZZLE_R,    VK_COMPONENT_SWIZZLE_G,
                                VK_COMPONENT_SWIZZLE_B,    VK_COMPONENT_SWIZZLE_A};
    if (self.pixelFormat == MTLPixelFormatA8Unorm) {
        map[2] = map[3] = map[4] = VK_COMPONENT_SWIZZLE_ZERO;
        map[5] = VK_COMPONENT_SWIZZLE_R;
    } else if (lumaAlpha && (fourcc != 'LA08' || self.usage != MTLTextureUsageShaderRead ||
                             self.swizzleKey != 0x05040302)) {
        map[3] = map[4] = VK_COMPONENT_SWIZZLE_R;
        map[5] = VK_COMPONENT_SWIZZLE_G;
    }
    if (s.red > 5 || s.green > 5 || s.blue > 5 || s.alpha > 5)
        return NO;
    info.components = (VkComponentMapping){map[s.red], map[s.green], map[s.blue], map[s.alpha]};
    return vkCreateImageView(gpu->vk, &info, NULL, &view) == VK_SUCCESS;
}
- (VkImageView)attachmentAtLevel:(NSUInteger)mip slice:(NSUInteger)layer {
    if (mip >= self.mipmapLevelCount || layer >= layers)
        return VK_NULL_HANDLE;
    if (self.mipmapLevelCount == 1 && layers == 1)
        return attachment;
    @synchronized(self) {
        NSNumber *key = @((layer << 32) | mip);
        NSValue *entry = subviews[key];
        if (entry)
            return entry.pointerValue;
        VkImageViewCreateInfo info = {
            .sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
            .image = image,
            .format = format,
            .viewType = VK_IMAGE_VIEW_TYPE_2D,
            .subresourceRange = {aspect, level + (uint32_t)mip, 1, slice + (uint32_t)layer, 1}};
        VkImageView result;
        if (vkCreateImageView(gpu->vk, &info, NULL, &result) != VK_SUCCESS)
            return VK_NULL_HANDLE;
        if (!subviews)
            subviews = [NSMutableDictionary dictionary];
        subviews[key] = [NSValue valueWithPointer:result];
        return result;
    }
}
- (void)dealloc {
    for (NSValue *v in subviews.allValues)
        vkDestroyImageView(gpu->vk, v.pointerValue, NULL);
    if (view)
        vkDestroyImageView(gpu->vk, view, NULL);
    if (attachment)
        vkDestroyImageView(gpu->vk, attachment, NULL);
    if (!_parent) {
        if (shareConnection)
            [self unshareImage];
        if (image)
            vkDestroyImage(gpu->vk, image, NULL);
        if (memory)
            vkFreeMemory(gpu->vk, memory, NULL);
        if (surface)
            CFRelease(surface);
    }
}
- (MTLTextureType)textureType {
    return _desc.textureType;
}
- (NSUInteger)width {
    return _desc.width;
}
- (NSUInteger)height {
    return _desc.height;
}
- (NSUInteger)depth {
    return _desc.depth;
}
- (NSUInteger)mipmapLevelCount {
    return _desc.mipmapLevelCount;
}
- (NSUInteger)arrayLength {
    return _desc.arrayLength;
}
- (NSUInteger)sampleCount {
    return _desc.sampleCount;
}
- (MTLPixelFormat)pixelFormat {
    return _desc.pixelFormat;
}
- (MTLTextureUsage)usage {
    return _desc.usage;
}
- (MTLTextureSwizzleChannels)swizzle {
    return _desc.swizzle;
}
- (uint32_t)swizzleKey {
    MTLTextureSwizzleChannels c = self.swizzle;
    return c.red | (c.green << 8) | (c.blue << 16) | (c.alpha << 24);
}
- (IOSurfaceRef)iosurface {
    return surface;
}
- (id<MTLBuffer>)buffer {
    return _backing;
}
- (id<MTLTexture>)parentTexture {
    return _parent;
}
- (NSUInteger)parentRelativeLevel {
    return _parent ? level - _parent->level : 0;
}
- (NSUInteger)parentRelativeSlice {
    return _parent ? slice - _parent->slice : 0;
}
- (id<MTLResource>)rootResource {
    return _backing ?: self.storage;
}
- (BOOL)isShareable {
    return surface != NULL;
}
- (BOOL)isFramebufferOnly {
    return NO;
}
- (BOOL)allowGPUOptimizedContents {
    return _desc.allowGPUOptimizedContents;
}
- (MTLTextureCompressionType)compressionType API_AVAILABLE(macos(12.5)) {
    // Cuprum never requests lossy storage, even when the descriptor permits it.
    return MTLTextureCompressionTypeLossless;
}
- (BOOL)isSparse {
    return NO;
}
- (MTLResourceID)gpuResourceID API_AVAILABLE(macos(13.0)) {
    return (MTLResourceID){0};
}
- (void)didModifyData {
}
- (id<MTLTexture>)newTextureViewWithPixelFormat:(MTLPixelFormat)p {
    return [self newTextureViewWithPixelFormat:p
                                   textureType:self.textureType
                                        levels:NSMakeRange(0, self.mipmapLevelCount)
                                        slices:NSMakeRange(0, layers)];
}
- (id<MTLTexture>)newTextureViewWithPixelFormat:(MTLPixelFormat)p
                                    textureType:(MTLTextureType)type
                                         levels:(NSRange)mips
                                         slices:(NSRange)slices {
    return [self newTextureViewWithPixelFormat:p
                                   textureType:type
                                        levels:mips
                                        slices:slices
                                       swizzle:MTLTextureSwizzleChannelsDefault];
}
- (id<MTLTexture>)newTextureViewWithPixelFormat:(MTLPixelFormat)p
                                    textureType:(MTLTextureType)type
                                         levels:(NSRange)mips
                                         slices:(NSRange)slices
                                        swizzle:(MTLTextureSwizzleChannels)s {
    MTLTextureDescriptor *d = [_desc copy];
    d.pixelFormat = p;
    d.textureType = type;
    d.swizzle = s;
    return [self newView:d levels:mips slices:slices];
}
- (CUTexture *)newView:(MTLTextureDescriptor *)d levels:(NSRange)mips slices:(NSRange)slices {
    MTLTextureType type = d.textureType;
    MTLPixelFormat p = d.pixelFormat;
    if (!fits(self.mipmapLevelCount, mips.location, mips.length) ||
        !fits(layers, slices.location, slices.length) || (cube(type) && slices.length % 6))
        return nil;
    CUTexture *t = [CUTexture new];
    t.parent = self;
    t.protectionOptions = self.protectionOptions;
    t.responsibleProcess = self.responsibleProcess;
    t.desc = d;
    t.desc.width = MAX(1, self.width >> mips.location);
    t.desc.height = MAX(1, self.height >> mips.location);
    t.desc.depth = MAX(1, self.depth >> mips.location);
    t.desc.mipmapLevelCount = mips.length;
    t.desc.arrayLength = slices.length / (cube(type) ? 6 : 1);
    t->level = level + mips.location;
    t->slice = slice + slices.location;
    t->layers = slices.length;
    t->format = CUFormat(p);
    t->aspect = CUAspect(p);
    if (aspect != VK_IMAGE_ASPECT_COLOR_BIT && (aspect & t->aspect) == t->aspect)
        t->format = format;
    else if (!t->format || pixel(p).bytes != blockBytes || t->aspect != aspect)
        return nil;
    t->blockSize = blockSize;
    t->blockBytes = pixel(p).bytes;
    t->gpu = gpu;
    t->image = image;
    t->uses = uses;
    t->options = d.resourceOptions;
    t->surface = surface;
    t->displayable = displayable;
    t.iosurfacePlane = _iosurfacePlane;
    t.backing = _backing;
    t.bufferBytesPerRow = _bufferBytesPerRow;
    t.bufferOffset = _bufferOffset;
    t.allocatedSize = self.allocatedSize;
    return [t createViews] ? t : nil;
}

- (CUTexture *)storage {
    CUTexture *t = self;
    while (t->_parent)
        t = t->_parent;
    return t;
}
- (pid_t)writer {
    id value = CFBridgingRelease(IOSurfaceCopyValue(surface, (__bridge CFStringRef)writerKey));
    return [value isKindOfClass:NSNumber.class] ? [value intValue] : 0;
}
- (void)publish:(pid_t)pid {
    IOSurfaceSetValue(surface, (__bridge CFStringRef)writerKey, (__bridge CFNumberRef) @(pid));
}
- (void)beginUse:(BOOL)writing {
    [super beginUse:writing];
    if (!surface || !writing)
        return;
    CUTexture *t = self.storage;
    @synchronized(t->planeState) {
        if (!t->planeState->pending++ && !t.writer)
            [t publish:getpid()];
    }
}
- (void)endUse:(BOOL)writing {
    firstTransition = NO;
    if (surface && writing) {
        CUTexture *t = self.storage;
        @synchronized(t->planeState) {
            if (!--t->planeState->pending && t.writer == getpid())
                [t publish:0];
        }
    }
    [super endUse:writing];
}

// A negative owner marks a CPU copy. A dead submitter leaves the old frame
// intact, whereas a dead copier can leave a mixture of two frames.
- (BOOL)copySurface:(BOOL)write {
    NSUInteger width = self.width * blockBytes;
    NSUInteger pitch = IOSurfaceGetBytesPerRowOfPlane(surface, _iosurfacePlane);
    IOSurfaceLockOptions flags = write ? 0 : kIOSurfaceLockReadOnly;
    for (unsigned attempt = 0; attempt < 200; ++attempt) {
        pid_t owner = self.writer;
        if (owner && owner != getpid()) {
            if (owner == INT_MIN || (owner < 0 && !write) || !kill(abs(owner), 0) ||
                errno != ESRCH) {
                usleep(5000);
                continue;
            }
        }
        uint32_t seed, after;
        if (IOSurfaceLock(surface, flags, &seed) != KERN_SUCCESS)
            return NO;
        if (write)
            [self publish:-getpid()];
        void *base = IOSurfaceGetBaseAddressOfPlane(surface, _iosurfacePlane);
        if (base) {
            BOOL stream =
                write && staging->uncached && width >= 64 && __builtin_cpu_supports("sse4.1");
            if (stream)
                _mm_mfence();
            for (NSUInteger i = 0; i < self.height; i++) {
                void *row = base + i * pitch;
                void *packed = staging->mapped + i * width;
                if (stream && !((uintptr_t)packed & 63))
                    streamRow(row, packed, width);
                else if (write)
                    memcpy(row, packed, width);
                else
                    memcpy(packed, row, width);
            }
            if (stream)
                _mm_mfence();
        }
        if (IOSurfaceUnlock(surface, flags, &after) != KERN_SUCCESS || !base)
            return NO;
        if (write) {
            [self publish:getpid()];
            seeded = YES;
            lastSeed = after;
            return YES;
        }
        if (owner == self.writer && seed == after) {
            seeded = YES;
            lastSeed = after;
            return YES;
        }
    }
    return NO;
}
- (BOOL)prepare:(VkCommandBuffer)cmd {
    if (_parent)
        return [_parent prepare:cmd];
    if (surface && seeded && !shared && !self.writer && IOSurfaceGetSeed(surface) == lastSeed &&
        !self.writer)
        return YES;
    if (surface && ![self copySurface:NO])
        return NO;
    if (_backing && ![_backing prepare:cmd])
        return NO;
    if (![self prepareOverwrite:cmd])
        return NO;
    if (staging || _backing)
        [self transfer:cmd download:NO];
    return YES;
}
- (BOOL)prepareOverwrite:(VkCommandBuffer)cmd {
    if (!initialised) {
        VkImageAspectFlags mask = format == VK_FORMAT_D32_SFLOAT_S8_UINT
                                      ? VK_IMAGE_ASPECT_DEPTH_BIT | VK_IMAGE_ASPECT_STENCIL_BIT
                                      : aspect;
        VkImageMemoryBarrier start = {
            .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            .oldLayout = VK_IMAGE_LAYOUT_UNDEFINED,
            .newLayout = VK_IMAGE_LAYOUT_GENERAL,
            .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
            .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
            .dstAccessMask = VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT,
            .image = image,
            .subresourceRange = {mask, 0, (uint32_t)self.mipmapLevelCount, 0, layers}};
        vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
                             VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 0, NULL, 0, NULL, 1, &start);
        initialised = firstTransition = YES;
    }
    return YES;
}
- (void)abortPrepare:(VkCommandBuffer)cmd {
    seeded = NO;
    if (firstTransition)
        initialised = NO;
}
- (void)transfer:(VkCommandBuffer)cmd download:(BOOL)download {
    CUBuffer *b = staging ?: _backing;
    VkBufferImageCopy copy = {.bufferOffset = _bufferOffset,
                              .bufferRowLength = (uint32_t)(_bufferBytesPerRow / blockBytes),
                              .imageSubresource = {aspect, 0, 0, 1},
                              .imageExtent = {(uint32_t)self.width, (uint32_t)self.height, 1}};
    if (download)
        vkCmdCopyImageToBuffer(cmd, image, VK_IMAGE_LAYOUT_GENERAL, b->buffer, 1, &copy);
    else
        vkCmdCopyBufferToImage(cmd, b->buffer, image, VK_IMAGE_LAYOUT_GENERAL, 1, &copy);
}
- (void)writeBack:(VkCommandBuffer)cmd {
    if (surface || _backing)
        [self.storage transfer:cmd download:YES];
}
- (BOOL)finishWrite {
    if (surface) {
        seeded = NO;
        return [self.storage copySurface:YES];
    }
    return !_backing || [_backing finishWrite];
}
- (BOOL)containsRegion:(MTLRegion)region mip:(NSUInteger)mip layer:(NSUInteger)layer {
    MTLOrigin o = region.origin;
    MTLSize n = region.size;
    return mip < self.mipmapLevelCount && layer < layers && !(o.x % blockSize) &&
           !(o.y % blockSize) && fits(MAX(self.width >> mip, 1), o.x, n.width) &&
           fits(MAX(self.height >> mip, 1), o.y, n.height) &&
           fits(MAX(self.depth >> mip, 1), o.z, n.depth);
}
- (void)copyBytes:(void *)bytes
              row:(NSUInteger)row
           stride:(NSUInteger)stride
           region:(MTLRegion)region
              mip:(NSUInteger)mip
            layer:(NSUInteger)layer
           upload:(BOOL)upload {
    if (!bytes || ![self containsRegion:region mip:mip layer:layer])
        return;
    NSUInteger active = (region.size.width + blockSize - 1) / blockSize * blockBytes;
    NSUInteger rows = (region.size.height + blockSize - 1) / blockSize;
    NSUInteger depth = region.size.depth;
    if (!row && rows == 1)
        row = active;
    if (!row || row < active || rows > NSUIntegerMax / row)
        return;
    if (!stride)
        stride = rows * row;
    if (!stride || stride < rows * row || depth > NSUIntegerMax / stride)
        return;
    NSUInteger tight = active * rows;
    BOOL combined = aspect == (VK_IMAGE_ASPECT_DEPTH_BIT | VK_IMAGE_ASPECT_STENCIL_BIT);
    NSUInteger texels = tight * depth / blockBytes;
    if (combined && texels > NSUIntegerMax / 5)
        return;
    CUBuffer *tmp = (CUBuffer *)[gpu newBufferWithLength:combined ? texels * 5 : tight * depth
                                                 options:MTLResourceStorageModeShared];
    if (!tmp)
        return;
    if (upload && !combined) {
        for (NSUInteger z = 0; z < depth; z++)
            for (NSUInteger y = 0; y < rows; y++)
                memcpy(tmp->mapped + z * tight + y * active, bytes + z * stride + y * row, active);
    }
    if (_backing) {
        [self waitUntilComplete];
        void *base = _backing.contents + _bufferOffset + region.origin.y * _bufferBytesPerRow +
                     region.origin.x * blockBytes;
        for (NSUInteger y = 0; y < rows; y++) {
            if (upload)
                memcpy(base + y * _bufferBytesPerRow, tmp->mapped + y * active, active);
            else
                memcpy(tmp->mapped + y * active, base + y * _bufferBytesPerRow, active);
        }
    } else {
        id<MTLCommandBuffer> cb = [[gpu newCommandQueue] commandBuffer];
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        if (!blit)
            return;
        if (combined) {
            if (upload)
                [self packDepth:tmp bytes:bytes row:row stride:stride size:region.size upload:YES];
            for (int i = 0; i < 2; i++) {
                MTLBlitOption option =
                    i ? MTLBlitOptionStencilFromDepthStencil : MTLBlitOptionDepthFromDepthStencil;
                NSUInteger offset = i ? texels * 4 : 0, pitch = region.size.width * (i ? 1 : 4);
                if (upload)
                    [blit copyFromBuffer:tmp
                               sourceOffset:offset
                          sourceBytesPerRow:pitch
                        sourceBytesPerImage:pitch * rows
                                 sourceSize:region.size
                                  toTexture:self
                           destinationSlice:layer
                           destinationLevel:mip
                          destinationOrigin:region.origin
                                    options:option];
                else
                    [blit copyFromTexture:self
                                     sourceSlice:layer
                                     sourceLevel:mip
                                    sourceOrigin:region.origin
                                      sourceSize:region.size
                                        toBuffer:tmp
                               destinationOffset:offset
                          destinationBytesPerRow:pitch
                        destinationBytesPerImage:pitch * rows
                                         options:option];
            }
        } else if (upload)
            [blit copyFromBuffer:tmp
                       sourceOffset:0
                  sourceBytesPerRow:active
                sourceBytesPerImage:tight
                         sourceSize:region.size
                          toTexture:self
                   destinationSlice:layer
                   destinationLevel:mip
                  destinationOrigin:region.origin];
        else
            [blit copyFromTexture:self
                             sourceSlice:layer
                             sourceLevel:mip
                            sourceOrigin:region.origin
                              sourceSize:region.size
                                toBuffer:tmp
                       destinationOffset:0
                  destinationBytesPerRow:active
                destinationBytesPerImage:tight];
        [blit endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.status != MTLCommandBufferStatusCompleted)
            return;
    }
    if (!upload && combined)
        [self packDepth:tmp bytes:bytes row:row stride:stride size:region.size upload:NO];
    else if (!upload) {
        for (NSUInteger z = 0; z < depth; z++)
            for (NSUInteger y = 0; y < rows; y++)
                memcpy(bytes + z * stride + y * row, tmp->mapped + z * tight + y * active, active);
    }
}
- (void)packDepth:(CUBuffer *)tmp
            bytes:(void *)bytes
              row:(NSUInteger)row
           stride:(NSUInteger)stride
             size:(MTLSize)n
           upload:(BOOL)upload {
    float *depth = tmp->mapped;
    uint8_t *stencil = (uint8_t *)(depth + n.width * n.height * n.depth);
    for (NSUInteger z = 0; z < n.depth; z++)
        for (NSUInteger y = 0; y < n.height; y++)
            for (NSUInteger x = 0; x < n.width; x++) {
                uint8_t *p = bytes + z * stride + y * row + x * blockBytes;
                if (blockBytes == 4) {
                    uint32_t bits;
                    if (upload) {
                        memcpy(&bits, p, 4);
                        *depth = (bits & 0xffffff) / 16777215.f;
                        *stencil = bits >> 24;
                    } else {
                        bits = (uint32_t)lrintf(fmaxf(0, fminf(1, *depth)) * 16777215.f) |
                               ((uint32_t)*stencil << 24);
                        memcpy(p, &bits, 4);
                    }
                } else if (upload) {
                    memcpy(depth, p, 4);
                    *stencil = p[4];
                } else {
                    memcpy(p, depth, 4);
                    p[4] = *stencil;
                }
                depth++;
                stencil++;
            }
}
- (void)getBytes:(void *)bytes
      bytesPerRow:(NSUInteger)row
    bytesPerImage:(NSUInteger)stride
       fromRegion:(MTLRegion)region
      mipmapLevel:(NSUInteger)mip
            slice:(NSUInteger)layer {
    [self copyBytes:bytes row:row stride:stride region:region mip:mip layer:layer upload:NO];
}
- (void)getBytes:(void *)bytes
     bytesPerRow:(NSUInteger)row
      fromRegion:(MTLRegion)region
     mipmapLevel:(NSUInteger)mip {
    [self getBytes:bytes bytesPerRow:row bytesPerImage:0 fromRegion:region mipmapLevel:mip slice:0];
}
- (void)replaceRegion:(MTLRegion)region
          mipmapLevel:(NSUInteger)mip
                slice:(NSUInteger)layer
            withBytes:(const void *)bytes
          bytesPerRow:(NSUInteger)row
        bytesPerImage:(NSUInteger)stride {
    [self copyBytes:(void *)bytes
                row:row
             stride:stride
             region:region
                mip:mip
              layer:layer
             upload:YES];
}
- (void)replaceRegion:(MTLRegion)region
          mipmapLevel:(NSUInteger)mip
            withBytes:(const void *)bytes
          bytesPerRow:(NSUInteger)row {
    [self replaceRegion:region
            mipmapLevel:mip
                  slice:0
              withBytes:bytes
            bytesPerRow:row
          bytesPerImage:0];
}

// A packed view must cover exactly the active pixels, not the row padding.
static BOOL packedPlane(MTLTextureDescriptor *d, IOSurfaceRef s, NSUInteger plane,
                        NSUInteger element) {
    if (d.width * 4 != IOSurfaceGetWidthOfPlane(s, plane) ||
        d.height != IOSurfaceGetHeightOfPlane(s, plane))
        return NO;
    if (d.pixelFormat == MTLPixelFormatRGBA32Uint && d.usage == MTLTextureUsageShaderWrite)
        return element == 4 && IOSurfaceGetBytesPerRowOfPlane(s, plane) % 16 == 0;
    return IOSurfaceGetPixelFormat(s) == '420f' && !plane && IOSurfaceGetPlaneCount(s) == 2 &&
           element == 1 && d.pixelFormat == MTLPixelFormatRGBA8Unorm &&
           d.usage == MTLTextureUsageShaderRead;
}

- (BOOL)attachSurface:(IOSurfaceRef)s plane:(NSUInteger)plane {
    NSUInteger count = IOSurfaceGetPlaneCount(s);
    if (plane >= MAX(count, 1) || self.sampleCount != 1 || self.mipmapLevelCount != 1 ||
        layers != 1 || blockSize != 1 || self.depth != 1 || aspect != VK_IMAGE_ASPECT_COLOR_BIT)
        return NO;
    NSUInteger width = IOSurfaceGetWidthOfPlane(s, plane),
               height = IOSurfaceGetHeightOfPlane(s, plane);
    NSUInteger pitch = IOSurfaceGetBytesPerRowOfPlane(s, plane);
    NSUInteger element = IOSurfaceGetBytesPerElementOfPlane(s, plane);
    // Core Image uses smaller textures inside padded intermediate surfaces.
    if (self.width > width || self.height > height ||
        (element && element != blockBytes && !packedPlane(_desc, s, plane, element)) ||
        pitch < self.width * blockBytes || self.height > IOSurfaceGetAllocSize(s) / pitch)
        return NO;
    uintptr_t start = (uintptr_t)IOSurfaceGetBaseAddress(s);
    uintptr_t base = (uintptr_t)IOSurfaceGetBaseAddressOfPlane(s, plane);
    if (!start || base < start ||
        !fits(IOSurfaceGetAllocSize(s), base - start,
              (self.height - 1) * pitch + self.width * blockBytes))
        return NO;
    surface = (IOSurfaceRef)CFRetain(s);
    _iosurfacePlane = plane;
    static NSMapTable<NSNumber *, CUPlane *> *planes;
    if (!planes)
        planes = [NSMapTable strongToWeakObjectsMapTable];
    NSNumber *key = @(((uint64_t)IOSurfaceGetID(s) << 32) | plane);
    planeState = [planes objectForKey:key];
    if (!planeState) {
        planeState = [CUPlane new];
        planeState->uses = uses;
        [planes setObject:planeState forKey:key];
    } else
        uses = planeState->uses;
    writerKey = [NSString stringWithFormat:@"CuprumWriter%lu", (unsigned long)plane];
    staging = (CUBuffer *)[gpu newBufferWithLength:self.width * self.height * blockBytes
                                           options:MTLResourceStorageModeShared];
    return staging != nil;
}
@end

@interface MTLTextureDescriptor (Display)
- (BOOL)isDisplayable;
- (NSUInteger)protectionOptions;
- (pid_t)responsibleProcess;
@end

@implementation CUDevice (Resources)
- (CUBuffer *)newBuffer:(NSUInteger)length
                options:(MTLResourceOptions)resourceOptions
              dedicated:(BOOL)dedicated {
    if (!length || length > NSUIntegerMax - 3)
        return nil;
    CUBuffer *b = [CUBuffer new];
    b->gpu = self;
    b->options = resourceOptions;
    b.length = length;
    VkBufferCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = (length + 3) & ~3ul,
        .usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT |
                 VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT | VK_BUFFER_USAGE_STORAGE_BUFFER_BIT |
                 VK_BUFFER_USAGE_INDEX_BUFFER_BIT | VK_BUFFER_USAGE_VERTEX_BUFFER_BIT |
                 VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT | VK_BUFFER_USAGE_UNIFORM_TEXEL_BUFFER_BIT |
                 VK_BUFFER_USAGE_STORAGE_TEXEL_BUFFER_BIT};
    if (deviceAddress)
        info.usage |= VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT;
    if (vkCreateBuffer(vk, &info, NULL, &b->buffer) != VK_SUCCESS)
        return nil;
    VkMemoryRequirements req;
    vkGetBufferMemoryRequirements(vk, b->buffer, &req);
    b.allocatedSize = req.size;
    if (!dedicated && req.size <= 256 * 1024 && [b allocateSmall:req])
        return b;
    if (!allocate(self, req, &b->uncached, &b->memory) ||
        vkBindBufferMemory(vk, b->buffer, b->memory, 0) != VK_SUCCESS ||
        vkMapMemory(vk, b->memory, 0, VK_WHOLE_SIZE, 0, &b->mapped) != VK_SUCCESS)
        return nil;
    return b;
}
- (CUBuffer *)newDisplayBuffer:(NSUInteger)length {
    return [self newBuffer:length options:MTLResourceStorageModeShared dedicated:YES];
}
- (id<MTLBuffer>)newBufferWithLength:(NSUInteger)length
                             options:(MTLResourceOptions)resourceOptions {
    return [self newBuffer:length options:resourceOptions dedicated:NO];
}
- (id<MTLBuffer>)newBufferWithBytes:(const void *)bytes
                             length:(NSUInteger)length
                            options:(MTLResourceOptions)resourceOptions {
    if (!bytes)
        return nil;
    CUBuffer *b = [self newBuffer:length options:resourceOptions dedicated:NO];
    if (b)
        memcpy(b->mapped, bytes, length);
    return b;
}
- (id<MTLBuffer>)newBufferWithBytesNoCopy:(void *)bytes
                                   length:(NSUInteger)length
                                  options:(MTLResourceOptions)resourceOptions
                              deallocator:(void (^)(void *, NSUInteger))release {
    if (!bytes)
        return nil;
    CUBuffer *b = [self newBuffer:length options:resourceOptions dedicated:NO];
    if (b)
        [b wrap:bytes deallocator:release];
    return b;
}
- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)d {
    return [self newTexture:d surface:NULL plane:0];
}
- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)d
                                 iosurface:(IOSurfaceRef)s
                                     plane:(NSUInteger)plane {
    return [self newTexture:d surface:s plane:plane];
}
- (id<MTLTexture>)newTexture:(MTLTextureDescriptor *)d
                     surface:(IOSurfaceRef)s
                       plane:(NSUInteger)plane {
    static NSMapTable<NSString *, CUTexture *> *cache;
    if (!s)
        return [self allocateTexture:d surface:NULL plane:0];
    if (d.textureType != MTLTextureType2D || d.depth != 1 || d.arrayLength != 1 ||
        d.sampleCount != 1 || d.mipmapLevelCount != 1)
        return nil;
    NSString *key = [NSString stringWithFormat:@"%u:%lu:%lu:%lu:%lu", IOSurfaceGetID(s),
                                               (unsigned long)plane, (unsigned long)d.pixelFormat,
                                               (unsigned long)d.width, (unsigned long)d.height];
    @synchronized(self) {
        if (!cache)
            cache = [NSMapTable strongToWeakObjectsMapTable];
        CUTexture *base = [cache objectForKey:key];
        if (base) {
            NSUInteger element = IOSurfaceGetBytesPerElementOfPlane(s, plane);
            if (element && element != base->blockBytes && !packedPlane(d, s, plane, element))
                return nil;
            CUTexture *t = [base newView:[d copy]
                                  levels:NSMakeRange(0, 1)
                                  slices:NSMakeRange(0, 1)];
            if (t && [d respondsToSelector:@selector(isDisplayable)] && [d isDisplayable])
                t->displayable = base->displayable = YES;
            return t;
        }
        CUTexture *t = [self allocateTexture:d surface:s plane:plane];
        if (t)
            [cache setObject:t forKey:key];
        return t;
    }
}
- (CUTexture *)allocateTexture:(MTLTextureDescriptor *)d
                       surface:(IOSurfaceRef)s
                         plane:(NSUInteger)plane {
    CUTexture *t = [CUTexture new];
    t->gpu = self;
    t.desc = [d copy];
    t->options = d.resourceOptions;
    if ([d respondsToSelector:@selector(protectionOptions)])
        t.protectionOptions = d.protectionOptions;
    if ([d respondsToSelector:@selector(responsibleProcess)])
        t.responsibleProcess = d.responsibleProcess;
    t->displayable = [d respondsToSelector:@selector(isDisplayable)] && [d isDisplayable];
    if (![t createImage:s plane:plane] || ![t createViews])
        return nil;
    return t;
}
@end

@interface CUHeap : NSObject <MTLHeap>
@property(copy) NSString *label;
@property(strong) CUDevice *gpu;
@property(copy) MTLHeapDescriptor *desc;
@property(strong) NSHashTable<CUResource *> *resources;
@end

@implementation CUHeap
- (id<MTLDevice>)device {
    return _gpu;
}
- (NSUInteger)size {
    return _desc.size;
}
- (MTLHeapType)type {
    return _desc.type;
}
- (MTLResourceOptions)resourceOptions {
    return _desc.resourceOptions;
}
- (MTLStorageMode)storageMode {
    return _desc.storageMode;
}
- (MTLCPUCacheMode)cpuCacheMode {
    return _desc.cpuCacheMode;
}
- (MTLHazardTrackingMode)hazardTrackingMode {
    return _desc.hazardTrackingMode;
}
- (NSUInteger)usedSize {
    NSUInteger bytes = 0;
    @synchronized(self) {
        for (CUResource *r in _resources)
            if (!r.isAliasable)
                bytes += r.allocatedSize;
    }
    return bytes;
}
- (NSUInteger)currentAllocatedSize {
    return self.usedSize;
}
- (NSUInteger)maxAvailableSizeWithAlignment:(NSUInteger)alignment {
    NSUInteger used = self.usedSize;
    NSUInteger remaining = self.size - MIN(self.size, used);
    return alignment ? remaining - remaining % alignment : remaining;
}
- (MTLPurgeableState)setPurgeableState:(MTLPurgeableState)state {
    @synchronized(self) {
        for (CUResource *r in _resources)
            [r setPurgeableState:state];
    }
    return state;
}
- (id)add:(CUResource *)r offset:(NSUInteger)offset {
    if (!r)
        return nil;
    @synchronized(self) {
        if (!fits(self.size, offset, r.allocatedSize))
            return nil;
        r.heap = self;
        r.heapOffset = offset;
        [_resources addObject:r];
    }
    return r;
}
- (id<MTLBuffer>)newBufferWithLength:(NSUInteger)n
                             options:(MTLResourceOptions)o
                              offset:(NSUInteger)offset {
    return [self add:(CUResource *)[_gpu newBufferWithLength:n options:o] offset:offset];
}
- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)d offset:(NSUInteger)offset {
    return [self add:(CUResource *)[_gpu newTextureWithDescriptor:d] offset:offset];
}
- (id<MTLBuffer>)newBufferWithLength:(NSUInteger)n options:(MTLResourceOptions)o {
    return [self newBufferWithLength:n options:o offset:self.usedSize];
}
- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)d {
    return [self newTextureWithDescriptor:d offset:self.usedSize];
}
@end

@implementation CUDevice (Heaps)
- (id<MTLHeap>)newHeapWithDescriptor:(MTLHeapDescriptor *)d {
    CUHeap *h = [CUHeap new];
    h.desc = d;
    h.gpu = self;
    h.resources = [NSHashTable weakObjectsHashTable];
    return h;
}
- (MTLSizeAndAlign)heapBufferSizeAndAlignWithLength:(NSUInteger)n options:(MTLResourceOptions)o {
    return (MTLSizeAndAlign){n <= NSUIntegerMax - 4095 ? (n + 4095) & ~4095ul : 0, 4096};
}
- (MTLSizeAndAlign)heapTextureSizeAndAlignWithDescriptor:(MTLTextureDescriptor *)d {
    id<MTLTexture> t = [self newTextureWithDescriptor:d];
    return (MTLSizeAndAlign){t.allocatedSize, 4096};
}
@end
