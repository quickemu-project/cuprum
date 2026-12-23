// SPDX-License-Identifier: GPL-3.0-only
#import "Texture.h"
#import "Queue.h"

static BOOL rangeIn(NSUInteger size, NSUInteger start, NSUInteger count) {
    return count && start < size && count <= size - start;
}

static VkImageSubresourceLayers subresource(CUTexture *t, NSUInteger mip, NSUInteger layer) {
    return (VkImageSubresourceLayers){t->aspect, t->level + (uint32_t)mip,
                                      t->slice + (uint32_t)layer, 1};
}

static VkOffset3D offset(MTLOrigin origin) {
    return (VkOffset3D){(int32_t)origin.x, (int32_t)origin.y, (int32_t)origin.z};
}

static VkExtent3D extent(MTLSize size) {
    return (VkExtent3D){(uint32_t)size.width, (uint32_t)size.height, (uint32_t)size.depth};
}

static MTLSize dimensions(CUTexture *t, NSUInteger mip) {
    return MTLSizeMake(MAX(t.width >> mip, 1), MAX(t.height >> mip, 1), MAX(t.depth >> mip, 1));
}

@implementation CUBlit
- (void)copyFromBuffer:(id<MTLBuffer>)src
          sourceOffset:(NSUInteger)a
              toBuffer:(id<MTLBuffer>)dst
     destinationOffset:(NSUInteger)b
                  size:(NSUInteger)n {
    if (!n)
        return;
    CUBuffer *s = (CUBuffer *)src, *d = (CUBuffer *)dst;
    if (!rangeIn(src.length, a, n) || !rangeIn(dst.length, b, n) ||
        (src == dst && a < b + n && b < a + n))
        return [cb fail:@"Invalid buffer copy"];
    [cb track:s write:NO];
    [cb track:d write:YES];
    VkBufferCopy copy = {a, b, n};
    [self barrier];
    vkCmdCopyBuffer(cb->cmd, s->buffer, d->buffer, 1, &copy);
}
- (void)fillBuffer:(id<MTLBuffer>)buffer range:(NSRange)r value:(uint8_t)value {
    if (!r.length)
        return;
    if (!rangeIn(buffer.length, r.location, r.length))
        return [cb fail:@"Invalid buffer fill"];
    if ((r.location | r.length) & 3) {
        id<MTLBuffer> bytes = [self.device newBufferWithLength:r.length
                                                       options:MTLResourceStorageModeShared];
        if (!bytes)
            return [cb fail:@"Cannot stage unaligned buffer fill"];
        memset(bytes.contents, value, r.length);
        return [self copyFromBuffer:bytes
                       sourceOffset:0
                           toBuffer:buffer
                  destinationOffset:r.location
                               size:r.length];
    }
    [cb track:buffer write:YES];
    [self barrier];
    vkCmdFillBuffer(cb->cmd, ((CUBuffer *)buffer)->buffer, r.location, r.length,
                    value * 0x01010101u);
}
- (void)copyFromTexture:(id<MTLTexture>)src
            sourceSlice:(NSUInteger)sl
            sourceLevel:(NSUInteger)sm
           sourceOrigin:(MTLOrigin)so
             sourceSize:(MTLSize)n
              toTexture:(id<MTLTexture>)dst
       destinationSlice:(NSUInteger)dl
       destinationLevel:(NSUInteger)dm
      destinationOrigin:(MTLOrigin)origin {
    CUTexture *s = (CUTexture *)src, *d = (CUTexture *)dst;
    if (![s containsRegion:(MTLRegion){so, n} mip:sm layer:sl] ||
        ![d containsRegion:(MTLRegion){origin, n} mip:dm layer:dl] ||
        s->blockBytes != d->blockBytes || s->blockSize != d->blockSize ||
        !(s->aspect & d->aspect) || s.sampleCount != d.sampleCount)
        return [cb fail:@"Invalid texture copy"];
    [cb track:s write:NO];
    if (d->surface && d.width == n.width && d.height == n.height)
        [cb overwrite:d];
    else
        [cb track:d write:YES];
    VkImageCopy copy = {subresource(s, sm, sl), offset(so), subresource(d, dm, dl), offset(origin),
                        extent(n)};
    copy.srcSubresource.aspectMask = copy.dstSubresource.aspectMask = s->aspect & d->aspect;
    [self barrier];
    vkCmdCopyImage(cb->cmd, s->image, VK_IMAGE_LAYOUT_GENERAL, d->image, VK_IMAGE_LAYOUT_GENERAL, 1,
                   &copy);
}
- (void)copyFromTexture:(id<MTLTexture>)src
            sourceSlice:(NSUInteger)sl
            sourceLevel:(NSUInteger)sm
              toTexture:(id<MTLTexture>)dst
       destinationSlice:(NSUInteger)dl
       destinationLevel:(NSUInteger)dm
             sliceCount:(NSUInteger)layers
             levelCount:(NSUInteger)levels {
    CUTexture *s = (CUTexture *)src, *d = (CUTexture *)dst;
    if (!s || !d || !rangeIn(s->layers, sl, layers) || !rangeIn(d->layers, dl, layers) ||
        !rangeIn(s.mipmapLevelCount, sm, levels) || !rangeIn(d.mipmapLevelCount, dm, levels))
        return [cb fail:@"Invalid texture subresources"];
    MTLOrigin zero = {0};
    for (NSUInteger i = 0; i < layers; i++)
        for (NSUInteger j = 0; j < levels; j++)
            [self copyFromTexture:s
                      sourceSlice:sl + i
                      sourceLevel:sm + j
                     sourceOrigin:zero
                       sourceSize:dimensions(s, sm + j)
                        toTexture:d
                 destinationSlice:dl + i
                 destinationLevel:dm + j
                destinationOrigin:zero];
}
- (void)copyFromTexture:(id<MTLTexture>)src toTexture:(id<MTLTexture>)dst {
    CUTexture *s = (CUTexture *)src, *d = (CUTexture *)dst;
    if (!s || !d)
        return [cb fail:@"Missing texture"];
    NSUInteger sm = 0, dm = 0;
    while (sm < s.mipmapLevelCount && dm < d.mipmapLevelCount) {
        MTLSize a = dimensions(s, sm), b = dimensions(d, dm);
        if (a.width == b.width && a.height == b.height && a.depth == b.depth)
            break;
        if (a.width > b.width || a.height > b.height || a.depth > b.depth)
            sm++;
        else
            dm++;
    }
    [self copyFromTexture:s
              sourceSlice:0
              sourceLevel:sm
                toTexture:d
         destinationSlice:0
         destinationLevel:dm
               sliceCount:MIN(s->layers, d->layers)
               levelCount:MIN(s.mipmapLevelCount - sm, d.mipmapLevelCount - dm)];
}

// A multisampled image cannot be the source of a Vulkan buffer copy.
// Resolve both depth and stencil, not the colour aspect of a packed view.
- (CUTexture *)resolve:(CUTexture *)s layer:(NSUInteger)layer {
    MTLTextureDescriptor *desc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:s.pixelFormat
                                                           width:s.width
                                                          height:s.height
                                                       mipmapped:NO];
    desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    desc.storageMode = MTLStorageModePrivate;
    CUTexture *d = (CUTexture *)[self.device newTextureWithDescriptor:desc];
    if (!d)
        return nil;
    [cb track:d write:YES];
    [self barrier];
    if (s->aspect == VK_IMAGE_ASPECT_COLOR_BIT) {
        VkImageResolve region = {.srcSubresource = subresource(s, 0, layer),
                                 .dstSubresource = subresource(d, 0, 0),
                                 .extent = extent(dimensions(s, 0))};
        vkCmdResolveImage(cb->cmd, s->image, VK_IMAGE_LAYOUT_GENERAL, d->image,
                          VK_IMAGE_LAYOUT_GENERAL, 1, &region);
    } else {
        VkRenderingAttachmentInfo attachment = {.sType =
                                                    VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
                                                .imageView = [s attachmentAtLevel:0 slice:layer],
                                                .imageLayout = VK_IMAGE_LAYOUT_GENERAL,
                                                .resolveMode = VK_RESOLVE_MODE_SAMPLE_ZERO_BIT,
                                                .resolveImageView = d->attachment,
                                                .resolveImageLayout = VK_IMAGE_LAYOUT_GENERAL,
                                                .loadOp = VK_ATTACHMENT_LOAD_OP_LOAD,
                                                .storeOp = VK_ATTACHMENT_STORE_OP_STORE};
        if (!attachment.imageView)
            return nil;
        VkRenderingInfo info = {
            .sType = VK_STRUCTURE_TYPE_RENDERING_INFO,
            .layerCount = 1,
            .renderArea.extent = {(uint32_t)s.width, (uint32_t)s.height},
            .pDepthAttachment = (s->aspect & VK_IMAGE_ASPECT_DEPTH_BIT) ? &attachment : NULL,
            .pStencilAttachment = (s->aspect & VK_IMAGE_ASPECT_STENCIL_BIT) ? &attachment : NULL};
        vkCmdBeginRendering(cb->cmd, &info);
        vkCmdEndRendering(cb->cmd);
    }
    return d;
}

- (void)packStencil:(CUTexture *)t
             buffer:(CUBuffer *)b
             offset:(NSUInteger)base
              pitch:(NSUInteger)pitch {
    static id<MTLComputePipelineState> pipeline;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      NSString *source =
          @"#include <metal_stdlib>\nusing namespace metal;\n"
           "kernel void collectSamples(texture2d_ms<uint, access::read> stencil [[texture(0)]],"
           " device uint *words [[buffer(0)]], constant uint &stride [[buffer(1)]],"
           " uint2 pos [[thread_position_in_grid]]) {"
           " uint word = 0;"
           " for(uint i=0; i<4; i++) word |= (stencil.read(pos, i).x & 255u) << (8*i);"
           " words[pos.y*stride+pos.x] = word; }";
      id<MTLLibrary> library = [self.device newLibraryWithSource:source options:nil error:NULL];
      id<MTLFunction> function = [library newFunctionWithName:@"collectSamples"];
      if (function)
          pipeline = [self.device newComputePipelineStateWithFunction:function error:NULL];
    });
    id<MTLTexture> stencil = [t newTextureViewWithPixelFormat:MTLPixelFormatX32_Stencil8];
    if (!pipeline || !stencil)
        return [cb fail:@"Cannot read multisample stencil"];
    uint32_t words = pitch / 4;
    id<MTLComputeCommandEncoder> encoder = [cb computeCommandEncoder];
    [encoder setComputePipelineState:pipeline];
    [encoder setTexture:stencil atIndex:0];
    [encoder setBuffer:b offset:base atIndex:0];
    [encoder setBytes:&words length:sizeof(words) atIndex:1];
    [encoder dispatchThreads:MTLSizeMake(t.width, t.height, 1)
        threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [encoder endEncoding];
}

- (void)transfer:(CUTexture *)t
           slice:(NSUInteger)layer
             mip:(NSUInteger)mip
          origin:(MTLOrigin)o
            size:(MTLSize)n
          buffer:(CUBuffer *)b
          offset:(NSUInteger)base
             row:(NSUInteger)row
          stride:(NSUInteger)stride
         options:(MTLBlitOption)options
          upload:(BOOL)upload {
    if (![t containsRegion:(MTLRegion){o, n} mip:mip layer:layer] || !b || base >= b.length)
        return [cb fail:@"Invalid image transfer"];
    if (upload && t->surface && t.width == n.width && t.height == n.height)
        [cb overwrite:t];
    else
        [cb track:t write:upload];
    [cb track:b write:!upload];
    if (t.sampleCount == 4 && t.width == n.width && t.height == n.height && t->layers == 1 &&
        row >= 4 * t.width &&
        ((!upload && (options & MTLBlitOptionStencilFromDepthStencil) &&
          t.pixelFormat == MTLPixelFormatDepth32Float_Stencil8) ||
         (upload && t.pixelFormat == MTLPixelFormatR8Uint))) {
        if ((row | base) & 3 || row > UINT32_MAX || b.length - base < 4 * t.width ||
            t.height - 1 > (b.length - base - 4 * t.width) / row)
            return [cb fail:@"Invalid stencil sample layout"];
        [self barrier];
        if (upload)
            CUUnpackStencil(cb, b, base, row, t);
        else
            [self packStencil:t buffer:b offset:base pitch:row];
        return;
    }
    if (t.sampleCount > 1) {
        if (upload || !(t = [self resolve:t layer:layer]))
            return [cb fail:@"Cannot transfer multisample texture"];
        layer = 0;
    }
    VkImageAspectFlags aspect = t->aspect;
    NSUInteger bytes = t->blockBytes, block = t->blockSize;
    if (aspect == (VK_IMAGE_ASPECT_DEPTH_BIT | VK_IMAGE_ASPECT_STENCIL_BIT)) {
        BOOL stencil = (options & MTLBlitOptionStencilFromDepthStencil) != 0;
        aspect = stencil ? VK_IMAGE_ASPECT_STENCIL_BIT : VK_IMAGE_ASPECT_DEPTH_BIT;
        bytes = stencil ? 1 : 4;
    }
    NSUInteger active = ((n.width + block - 1) / block) * bytes;
    NSUInteger rows = (n.height + block - 1) / block;
    if (!row)
        row = active;
    if (row < active || row % bytes || row / bytes > UINT32_MAX / block ||
        rows > NSUIntegerMax / row || base % bytes)
        return [cb fail:@"Invalid image row pitch"];
    if (!stride)
        stride = rows * row;
    NSUInteger available = b.length - base;
    NSUInteger span = (rows - 1) * row + active;
    if (stride < rows * row || stride % row || stride / row > UINT32_MAX / block ||
        span > available || n.depth - 1 > (available - span) / stride)
        return [cb fail:@"Invalid image transfer length"];
    VkBufferImageCopy copy = {.bufferOffset = base,
                              .bufferRowLength = (uint32_t)(row / bytes * block),
                              .bufferImageHeight = (uint32_t)(stride / row * block),
                              .imageSubresource = subresource(t, mip, layer),
                              .imageOffset = offset(o),
                              .imageExtent = extent(n)};
    copy.imageSubresource.aspectMask = aspect;
    [self barrier];
    if (upload)
        vkCmdCopyBufferToImage(cb->cmd, b->buffer, t->image, VK_IMAGE_LAYOUT_GENERAL, 1, &copy);
    else
        vkCmdCopyImageToBuffer(cb->cmd, t->image, VK_IMAGE_LAYOUT_GENERAL, b->buffer, 1, &copy);
}
- (void)copyFromBuffer:(id<MTLBuffer>)b
           sourceOffset:(NSUInteger)base
      sourceBytesPerRow:(NSUInteger)row
    sourceBytesPerImage:(NSUInteger)stride
             sourceSize:(MTLSize)n
              toTexture:(id<MTLTexture>)t
       destinationSlice:(NSUInteger)layer
       destinationLevel:(NSUInteger)mip
      destinationOrigin:(MTLOrigin)o
                options:(MTLBlitOption)options {
    [self transfer:(CUTexture *)t
             slice:layer
               mip:mip
            origin:o
              size:n
            buffer:(CUBuffer *)b
            offset:base
               row:row
            stride:stride
           options:options
            upload:YES];
}
- (void)copyFromBuffer:(id<MTLBuffer>)b
           sourceOffset:(NSUInteger)base
      sourceBytesPerRow:(NSUInteger)row
    sourceBytesPerImage:(NSUInteger)stride
             sourceSize:(MTLSize)n
              toTexture:(id<MTLTexture>)t
       destinationSlice:(NSUInteger)layer
       destinationLevel:(NSUInteger)mip
      destinationOrigin:(MTLOrigin)o {
    [self copyFromBuffer:b
               sourceOffset:base
          sourceBytesPerRow:row
        sourceBytesPerImage:stride
                 sourceSize:n
                  toTexture:t
           destinationSlice:layer
           destinationLevel:mip
          destinationOrigin:o
                    options:0];
}
- (void)copyFromTexture:(id<MTLTexture>)t
                 sourceSlice:(NSUInteger)layer
                 sourceLevel:(NSUInteger)mip
                sourceOrigin:(MTLOrigin)o
                  sourceSize:(MTLSize)n
                    toBuffer:(id<MTLBuffer>)b
           destinationOffset:(NSUInteger)base
      destinationBytesPerRow:(NSUInteger)row
    destinationBytesPerImage:(NSUInteger)stride
                     options:(MTLBlitOption)options {
    [self transfer:(CUTexture *)t
             slice:layer
               mip:mip
            origin:o
              size:n
            buffer:(CUBuffer *)b
            offset:base
               row:row
            stride:stride
           options:options
            upload:NO];
}
- (void)copyFromTexture:(id<MTLTexture>)t
                 sourceSlice:(NSUInteger)layer
                 sourceLevel:(NSUInteger)mip
                sourceOrigin:(MTLOrigin)o
                  sourceSize:(MTLSize)n
                    toBuffer:(id<MTLBuffer>)b
           destinationOffset:(NSUInteger)base
      destinationBytesPerRow:(NSUInteger)row
    destinationBytesPerImage:(NSUInteger)stride {
    [self copyFromTexture:t
                     sourceSlice:layer
                     sourceLevel:mip
                    sourceOrigin:o
                      sourceSize:n
                        toBuffer:b
               destinationOffset:base
          destinationBytesPerRow:row
        destinationBytesPerImage:stride
                         options:0];
}
- (void)generateMipmapsForTexture:(id<MTLTexture>)texture {
    CUTexture *t = (CUTexture *)texture;
    if (!t || t->aspect != VK_IMAGE_ASPECT_COLOR_BIT || t->blockSize != 1)
        return [cb fail:@"Unsupported mipmap format"];
    [cb track:t write:YES];
    VkFormatProperties props;
    vkGetPhysicalDeviceFormatProperties(cb->gpu->physical, t->format, &props);
    VkFilter filter =
        (props.optimalTilingFeatures & VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT)
            ? VK_FILTER_LINEAR
            : VK_FILTER_NEAREST;
    for (NSUInteger i = 1; i < t.mipmapLevelCount; i++) {
        MTLSize a = dimensions(t, i - 1), b = dimensions(t, i);
        VkImageBlit blit = {
            .srcSubresource = subresource(t, i - 1, 0),
            .dstSubresource = subresource(t, i, 0),
            .srcOffsets[1] = {(int32_t)a.width, (int32_t)a.height, (int32_t)a.depth},
            .dstOffsets[1] = {(int32_t)b.width, (int32_t)b.height, (int32_t)b.depth}};
        blit.srcSubresource.layerCount = blit.dstSubresource.layerCount = t->layers;
        [self barrier];
        vkCmdBlitImage(cb->cmd, t->image, VK_IMAGE_LAYOUT_GENERAL, t->image,
                       VK_IMAGE_LAYOUT_GENERAL, 1, &blit, filter);
    }
}
- (void)synchronizeResource:(id<MTLResource>)resource {
    [cb track:resource write:YES];
    [self barrier];
}
- (void)synchronizeTexture:(id<MTLTexture>)t slice:(NSUInteger)layer level:(NSUInteger)mip {
    [self synchronizeResource:t];
}
- (void)optimizeContentsForCPUAccess:(id<MTLTexture>)t {
    [self synchronizeResource:t];
}
- (void)optimizeContentsForCPUAccess:(id<MTLTexture>)t
                               slice:(NSUInteger)layer
                               level:(NSUInteger)mip {
    [self synchronizeResource:t];
}
- (void)optimizeContentsForGPUAccess:(id<MTLTexture>)t {
    [cb track:t write:NO];
}
- (void)optimizeContentsForGPUAccess:(id<MTLTexture>)t
                               slice:(NSUInteger)layer
                               level:(NSUInteger)mip {
    [cb track:t write:NO];
}
- (void)updateFence:(id<MTLFence>)fence {
    [self barrier];
}
- (void)waitForFence:(id<MTLFence>)fence {
    [self barrier];
}
@end
