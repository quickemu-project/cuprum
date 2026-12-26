// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import "Cuprum.h"
#import "Render.h"
#import <IOSurface/IOSurface.h>

@class CUCommandBuffer;
VkFormat CUFormat(MTLPixelFormat format);
VkImageAspectFlags CUAspect(MTLPixelFormat format);

@interface CUResource : NSObject <MTLResource> {
  @public
    CUDevice *gpu;
    dispatch_group_t uses;
    MTLResourceOptions options;
}
@property(copy) NSString *label;
@property NSUInteger protectionOptions;
@property pid_t responsibleProcess;
@property NSUInteger allocatedSize, heapOffset;
@property(strong) id<MTLHeap> heap;
- (void)beginUse:(BOOL)writing;
- (BOOL)prepare:(VkCommandBuffer)cmd;
- (void)abortPrepare:(VkCommandBuffer)cmd;
- (void)writeBack:(VkCommandBuffer)cmd;
- (BOOL)finishWrite;
- (void)endUse:(BOOL)writing;
- (BOOL)isComplete;
- (void)waitUntilComplete;
@end

@interface CUBuffer : CUResource <MTLBuffer> {
  @public
    VkBuffer buffer;
    VkDeviceMemory memory;
    BOOL uncached;
    id allocation;
    void *mapped, *external, *pages;
    void (^releaseBytes)(void *, NSUInteger);
}
@property NSUInteger length;
- (void)wrap:(void *)bytes deallocator:(void (^)(void *, NSUInteger))release;
- (uint64_t)gpuAddress;
- (void)setArgumentTexture:(CUTexture *)texture atOffset:(NSUInteger)offset;
- (CUTexture *)argumentTextureAtOffset:(NSUInteger)offset;
@end

@interface CUBuffer (Small)
- (BOOL)allocateSmall:(VkMemoryRequirements)req;
@end

@interface CUDevice (DisplayBuffer)
- (CUBuffer *)newDisplayBuffer:(NSUInteger)length;
@end

@interface CUTexture : CUResource <MTLTexture> {
  @public
    VkImage image;
    VkDeviceMemory memory;
    io_connect_t shareConnection;
    BOOL shared;
    VkImageView view, attachment;
    VkImageAspectFlags aspect;
    VkFormat format;
    IOSurfaceRef surface;
    uint32_t level, slice, layers, blockBytes, blockSize;
    BOOL lumaAlpha, displayable;
}
- (CUTexture *)storage;
- (BOOL)prepareOverwrite:(VkCommandBuffer)cmd;
- (VkImageView)attachmentAtLevel:(NSUInteger)mip slice:(NSUInteger)layer;
- (BOOL)containsRegion:(MTLRegion)region mip:(NSUInteger)mip layer:(NSUInteger)layer;
@end

@interface CUTexture (Share)
- (BOOL)tryShareImage:(VkImageCreateInfo)info;
- (void)unshareImage;
@end

@interface CUBlit : CUEncoder <MTLBlitCommandEncoder>
@end

void CUUnpackStencil(CUCommandBuffer *cb, CUBuffer *b, NSUInteger base, NSUInteger pitch,
                     CUTexture *target);
