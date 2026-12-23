// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import "Cuprum.h"

@class CUTexture;

@interface CUCommandBuffer : NSObject <MTLCommandBuffer> {
  @public
    CUDevice *gpu;
    VkCommandBuffer cmd;
}
@property(copy) NSString *label;
- (void)track:(id)object write:(BOOL)write;
- (void)overwrite:(CUTexture *)texture;
- (void)keepAlive:(id)object;
- (void)fail:(NSString *)message;
@end

@interface CUDisplayCopy : NSObject
+ (instancetype)reserve:(CUTexture *)texture;
- (BOOL)encode:(VkCommandBuffer)cmd;
- (void)ready;
@end
