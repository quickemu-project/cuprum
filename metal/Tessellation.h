// SPDX-License-Identifier: GPL-3.0-only
#import "Cuprum.h"

@class CUShader;

@interface CUTessellation : NSObject {
  @public
    VkShaderModule vertex, control, evaluation;
    uint32_t points, indexBytes, slotCount, slots[8];
    NSUInteger factorBytes;
    MTLTessellationFactorStepFunction step;
}
- (instancetype)initWithDevice:(CUDevice *)device
                    descriptor:(MTLRenderPipelineDescriptor *)descriptor
                        shader:(CUShader *)shader
                         error:(NSError **)error;
@end
