// SPDX-License-Identifier: GPL-3.0-only
#import <Metal/Metal.h>
#import <Foundation/Foundation.h>

// Exercise the selected device, including the copy from GPU-only storage.
int main(void) {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) {
            fprintf(stderr, "No default Metal device\n");
            return 1;
        }
        printf("Device: %s, registry ID: %llu\n", device.name.UTF8String, device.registryID);
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLCommandBuffer> batch = [queue commandBuffer];
        id<MTLBuffer> gpu = [device newBufferWithLength:4096 options:MTLResourceStorageModePrivate];
        id<MTLBuffer> result = [device newBufferWithLength:gpu.length
                                                   options:MTLResourceStorageModeShared];
        id<MTLBlitCommandEncoder> blit = [batch blitCommandEncoder];
        if (!blit || !gpu || !result.contents)
            return 1;
        [blit fillBuffer:gpu range:NSMakeRange(0, gpu.length) value:0x29];
        [blit copyFromBuffer:gpu
                 sourceOffset:0
                     toBuffer:result
            destinationOffset:0
                         size:gpu.length];
        [blit endEncoding];
        [batch commit];
        [batch waitUntilCompleted];
        if (batch.status != MTLCommandBufferStatusCompleted) {
            NSLog(@"Command failed: %@", batch.error);
            return 1;
        }
        for (NSUInteger i = 0; i < result.length; ++i)
            if (((const unsigned char *)result.contents)[i] != 0x29) {
                fprintf(stderr, "Read-back mismatch at byte %lu\n", (unsigned long)i);
                return 1;
            }
        puts("Metal blit and read-back passed");
        return 0;
    }
}
