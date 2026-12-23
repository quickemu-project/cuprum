// SPDX-License-Identifier: GPL-3.0-only
#import "Cuprum.h"

@class CUCommandBuffer, CUShader, CUBuffer, CUTexture, CUDescriptorPool, CUTessellation;

@interface CUSampler : NSObject <MTLSamplerState> {
  @public
    VkSampler sampler;
    MTLSamplerDescriptor *descriptor;
    CUDevice *gpu;
}
- (CUSampler *)clampMin:(float)low max:(float)high;
@end

@interface CUBindings : NSObject {
  @public
    CUBuffer *buffers[32];
    VkDeviceSize offsets[32];
    CUTexture *textures[128];
    CUSampler *samplers[16];
    CUTexture *fetch[8];
}
@end

@interface CUPipelineLayout : NSObject {
  @public
    CUDevice *gpu;
    CUShader *shaders[2];
    VkDescriptorSetLayout sets[2];
    VkPipelineLayout layout;
    VkPipelineBindPoint bindPoint;
}
- (instancetype)initWithDevice:(CUDevice *)device
                        shader:(CUShader *)first
                      fragment:(CUShader *)fragment
                    firstStage:(VkShaderStageFlagBits)stage;
@end

@interface CUEncoder : NSObject <MTLCommandEncoder> {
  @protected
    CUCommandBuffer *cb;
    CUDescriptorPool *pool;
}
@property(copy) NSString *label;
- (instancetype)initWithCommandBuffer:(CUCommandBuffer *)commandBuffer;
- (BOOL)bind:(CUPipelineLayout *)pipeline stage:(NSUInteger)stage resources:(CUBindings *)resources;
- (BOOL)reject:(NSString *)reason;
- (void)barrier;
- (void)finishWrites;
- (void)useResource:(id<MTLResource>)resource usage:(MTLResourceUsage)usage;
- (void)useResources:(const id<MTLResource>[])resources
               count:(NSUInteger)count
               usage:(MTLResourceUsage)usage;
- (void)useHeap:(id<MTLHeap>)heap;
- (void)useHeaps:(const id<MTLHeap>[])heaps count:(NSUInteger)count;
@end

@interface CURenderEncoder : CUEncoder <MTLRenderCommandEncoder>
@property(strong) CUBuffer *factorBuffer;
@property NSUInteger factorOffset, factorStride;
@property float factorScale;
- (CUTessellation *)tessellation;
- (CUBindings *)vertexBindings;
- (VkPipelineLayout)patchLayout;
- (BOOL)preparePatchDraw;
- (instancetype)initWithCommandBuffer:(CUCommandBuffer *)commandBuffer
                           descriptor:(MTLRenderPassDescriptor *)descriptor;
@end

@interface CUComputeEncoder : CUEncoder <MTLComputeCommandEncoder>
@end
