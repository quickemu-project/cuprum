// SPDX-License-Identifier: GPL-3.0-only
// https://docs.vulkan.org/spec/latest/chapters/copies.html
#import "Queue.h"
#import "Texture.h"
#include "VirtioGPUUserAPI.h"
#import <objc/runtime.h>

// A twin belongs to the IOSurface, not to a particular texture view or
// command buffer. Keep both scanout blobs mapped until the kernel lets go.
@interface CUDisplayPair : NSObject {
  @public
    io_connect_t connection;
    IOSurfaceID surfaceID;
    CUBuffer *buffers[2];
    CUTexture *bgra;
    uint64_t generation;
}
- (instancetype)initWithTexture:(CUTexture *)texture;
@end

@implementation CUDisplayPair
- (instancetype)initWithTexture:(CUTexture *)texture {
    if (!(self = [super init]))
        return nil;
    CUDevice *device = texture->gpu;
    if (IOServiceOpen(device->accelerator, mach_task_self(), kVGUCAccelType, &connection) !=
        KERN_SUCCESS)
        return nil;

    NSUInteger width = texture.width, height = texture.height;
    uint64_t ids[2];
    for (unsigned i = 0; i < 2; ++i) {
        buffers[i] = [device newDisplayBuffer:width * height * 4];
        if (!buffers[i])
            return nil;
        ids[i] = vn_macos_device_memory_res_id(device->vk, buffers[i]->memory);
        if (!ids[i])
            return nil;
    }
    uint64_t args[] = {IOSurfaceGetID(texture->surface), ids[0], width, height, width * 4, ids[1]};
    if (IOConnectCallScalarMethod(connection, kVGUCSetTwin, args, 6, NULL, NULL) != KERN_SUCCESS)
        return nil;
    surfaceID = args[0];
    return self;
}

- (void)dealloc {
    if (surfaceID) {
        uint64_t args[] = {surfaceID, 0, 0, 0, 0};
        IOConnectCallScalarMethod(connection, kVGUCSetTwin, args, 5, NULL, NULL);
    }
    if (connection)
        IOServiceClose(connection);
}
@end

static BOOL displayTarget(CUTexture *texture) {
    if (texture->displayable)
        return YES;
    id marked = CFBridgingRelease(IOSurfaceCopyValue(texture->surface, CFSTR("IsDisplayable")));
    if (!marked) {
        id properties =
            CFBridgingRelease(IOSurfaceCopyValue(texture->surface, CFSTR("CreationProperties")));
        if ([properties isKindOfClass:NSDictionary.class])
            marked = properties[@"IsDisplayable"];
    }
    if ([marked isKindOfClass:NSNumber.class])
        return [marked boolValue];

    // Some WindowServer builds omit the displayable hint. Only allocate
    // twins for full-sized render targets matching the active display mode.
    io_service_t fb =
        IOServiceGetMatchingService(MACH_PORT_NULL, IOServiceMatching("CuprumGPUFramebuffer"));
    if (!fb)
        return NO;
    NSNumber *width =
        CFBridgingRelease(IORegistryEntryCreateCFProperty(fb, CFSTR("CuprumGPUWidth"), NULL, 0));
    NSNumber *height =
        CFBridgingRelease(IORegistryEntryCreateCFProperty(fb, CFSTR("CuprumGPUHeight"), NULL, 0));
    IOObjectRelease(fb);
    return width.unsignedIntegerValue == texture.width &&
           height.unsignedIntegerValue == texture.height;
}

@implementation CUDisplayCopy {
    CUDisplayPair *_pair;
    CUTexture *_texture;
    uint64_t _frame, _target;
}

+ (instancetype)reserve:(CUTexture *)texture {
    if (!texture->surface || strcmp(getprogname(), "WindowServer") || texture.sampleCount != 1 ||
        texture->aspect != VK_IMAGE_ASPECT_COLOR_BIT || texture->level || texture->slice ||
        texture.width != IOSurfaceGetWidth(texture->surface) ||
        texture.height != IOSurfaceGetHeight(texture->surface))
        return nil;
    switch (IOSurfaceGetPixelFormat(texture->surface)) {
    case 'BGRA':
    case 'l10r':
    case 'RGhA':
        break;
    default:
        return nil;
    }

    static char key;
    id surface = (__bridge id)texture->surface;
    @synchronized(surface) {
        CUDisplayPair *pair = objc_getAssociatedObject(surface, &key);
        if (!pair) {
            if (!displayTarget(texture))
                return nil;
            pair = [[CUDisplayPair alloc] initWithTexture:texture];
            if (!pair)
                return nil;
            objc_setAssociatedObject(surface, &key, pair, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        uint64_t args[] = {pair->surfaceID, pair->generation + 1, 0}, reply[2];
        uint32_t count = 2;
        if (IOConnectCallScalarMethod(pair->connection, kVGUCTwinMark, args, 3, reply, &count) !=
                KERN_SUCCESS ||
            count != 2 || reply[1] > 1)
            return nil;
        CUDisplayCopy *copy = [self new];
        copy->_pair = pair;
        copy->_texture = texture;
        copy->_frame = pair->generation = args[1];
        copy->_target = reply[1];
        return copy;
    }
}

- (BOOL)encode:(VkCommandBuffer)cmd {
    @synchronized((__bridge id)_texture->surface) {
        if (_pair->generation != _frame) {
            _frame = 0;
            return YES;
        }
    }
    VkImage image = _texture->image;
    uint32_t width = _texture.width, height = _texture.height;
    VkImageSubresourceLayers layer = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
    if (_texture->format != VK_FORMAT_B8G8R8A8_UNORM &&
        _texture->format != VK_FORMAT_B8G8R8A8_SRGB) {
        if (!_pair->bgra) {
            MTLTextureDescriptor *desc =
                [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                   width:width
                                                                  height:height
                                                               mipmapped:NO];
            desc.storageMode = MTLStorageModePrivate;
            _pair->bgra = (CUTexture *)[_texture->gpu newTextureWithDescriptor:desc];
        }
        if (!_pair->bgra)
            return NO;
        VkImageMemoryBarrier transition = {
            .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            .oldLayout = VK_IMAGE_LAYOUT_UNDEFINED,
            .newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
            .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
            .image = _pair->bgra->image,
            .subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1},
            .dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT};
        vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                             0, 0, NULL, 0, NULL, 1, &transition);
        VkOffset3D end = {(int32_t)width, (int32_t)height, 1};
        VkImageBlit region = {.srcSubresource = layer,
                              .srcOffsets[1] = end,
                              .dstSubresource = layer,
                              .dstOffsets[1] = end};
        vkCmdBlitImage(cmd, image, VK_IMAGE_LAYOUT_GENERAL, _pair->bgra->image,
                       transition.newLayout, 1, &region, VK_FILTER_NEAREST);
        transition.oldLayout = transition.newLayout;
        transition.newLayout = VK_IMAGE_LAYOUT_GENERAL;
        transition.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
        transition.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
        vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0,
                             0, NULL, 0, NULL, 1, &transition);
        image = _pair->bgra->image;
    }

    VkBufferImageCopy region = {.imageSubresource = layer, .imageExtent = {width, height, 1}};
    vkCmdCopyImageToBuffer(cmd, image, VK_IMAGE_LAYOUT_GENERAL, _pair->buffers[_target]->buffer, 1,
                           &region);
    return YES;
}

- (void)ready {
    if (!_frame)
        return;
    uint64_t args[] = {_pair->surfaceID, _frame, 1}, reply[2];
    uint32_t count = 2;
    IOConnectCallScalarMethod(_pair->connection, kVGUCTwinMark, args, 3, reply, &count);
}
@end
