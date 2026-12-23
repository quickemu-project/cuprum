// SPDX-License-Identifier: GPL-3.0-only
#import "Texture.h"

// One map per small buffer can exhaust the guest's global host-memory ranges.
// Keep each block mapped and return its slots only after the last GPU use.
enum { blockSize = 4 << 20, largestSlot = 256 << 10 };
@interface CUBlock : NSObject {
  @public
    VkDeviceMemory memory;
    uint8_t *base;
    uint32_t type;
    NSUInteger stride;
    NSMutableIndexSet *slots;
}
@end
@implementation CUBlock
@end

@interface CUSlot : NSObject {
  @public
    CUBlock *block;
    NSUInteger index;
}
@end
@implementation CUSlot
- (void)dealloc {
    @synchronized(CUBlock.class) {
        [block->slots addIndex:index];
    }
}
@end

@implementation CUBuffer (Small)
- (BOOL)allocateSmall:(VkMemoryRequirements)req {
    if (!req.size || req.size > largestSlot || req.alignment > largestSlot)
        return NO;
    NSUInteger stride = 256;
    while (stride < req.size || stride < req.alignment)
        stride *= 2;
    static NSMutableArray<CUBlock *> *blocks;
    @synchronized(CUBlock.class) {
        CUBlock *block = nil;
        for (CUBlock *candidate in blocks) {
            if (candidate->stride == stride && (req.memoryTypeBits & (1u << candidate->type)) &&
                candidate->slots.count) {
                block = candidate;
                break;
            }
        }
        if (!block) {
            VkMemoryPropertyFlags host =
                VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
            for (uint32_t i = 0; i < gpu->memory.memoryTypeCount; i++) {
                if (!(req.memoryTypeBits & (1u << i)) ||
                    (gpu->memory.memoryTypes[i].propertyFlags & host) != host)
                    continue;
                VkMemoryAllocateFlagsInfo flags = {.sType =
                                                       VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_FLAGS_INFO,
                                                   .flags = VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT};
                VkMemoryAllocateInfo info = {.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                                             .pNext = gpu->deviceAddress ? &flags : NULL,
                                             .allocationSize = blockSize,
                                             .memoryTypeIndex = i};
                VkDeviceMemory arena;
                if (vkAllocateMemory(gpu->vk, &info, NULL, &arena) != VK_SUCCESS)
                    continue;
                void *base;
                if (vkMapMemory(gpu->vk, arena, 0, blockSize, 0, &base) != VK_SUCCESS) {
                    vkFreeMemory(gpu->vk, arena, NULL);
                    continue;
                }
                block = [CUBlock new];
                block->memory = arena;
                block->base = base;
                block->type = i;
                block->stride = stride;
                block->slots = [NSMutableIndexSet
                    indexSetWithIndexesInRange:NSMakeRange(0, blockSize / stride)];
                if (!blocks)
                    blocks = [NSMutableArray new];
                [blocks addObject:block];
                break;
            }
            if (!block)
                return NO;
        }
        NSUInteger index = block->slots.firstIndex;
        NSUInteger offset = index * stride;
        if (vkBindBufferMemory(gpu->vk, buffer, block->memory, offset) != VK_SUCCESS)
            return NO;
        [block->slots removeIndex:index];
        CUSlot *slot = [CUSlot new];
        slot->block = block;
        slot->index = index;
        allocation = slot;
        memory = block->memory;
        mapped = block->base + offset;
        memset(mapped, 0, req.size);
        return YES;
    }
}
@end
