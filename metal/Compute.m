// SPDX-License-Identifier: GPL-3.0-only
// https://developer.apple.com/documentation/metal/mtlcomputecommandencoder
// https://docs.vulkan.org/spec/latest/chapters/descriptorsets.html
#import "Render.h"
#import "Shader.h"
#import "Queue.h"
#import "Texture.h"

@implementation CUBindings
@end

@implementation CUPipelineLayout
- (instancetype)initWithDevice:(CUDevice *)device
                        shader:(CUShader *)first
                      fragment:(CUShader *)fragment
                    firstStage:(VkShaderStageFlagBits)firstStage {
    if (!(self = [super init]) || !first)
        return nil;
    BOOL compute = firstStage == VK_SHADER_STAGE_COMPUTE_BIT;
    BOOL patches = firstStage == VK_SHADER_STAGE_TESSELLATION_EVALUATION_BIT;
    gpu = device;
    shaders[0] = first;
    shaders[1] = fragment;
    bindPoint = compute ? VK_PIPELINE_BIND_POINT_COMPUTE : VK_PIPELINE_BIND_POINT_GRAPHICS;
    uint32_t count = fragment ? 2 : 1;
    for (uint32_t i = 0; i < count; ++i) {
        CUShader *shader = shaders[i];
        VkShaderStageFlags stage = i ? VK_SHADER_STAGE_FRAGMENT_BIT : firstStage;
        if (shader->bindingCount > 256)
            return nil;
        VkDescriptorSetLayoutBinding entries[256];
        for (NSUInteger j = 0; j < shader->bindingCount; ++j) {
            CUBinding b = shader->bindings[j];
            if (b.set != i || b.count > 128)
                return nil;
            entries[j] =
                (VkDescriptorSetLayoutBinding){b.binding, b.type, MAX(b.count, 1), stage, NULL};
        }
        VkDescriptorSetLayoutCreateInfo info = {
            .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
            .bindingCount = shader->bindingCount,
            .pBindings = entries};
        if (vkCreateDescriptorSetLayout(gpu->vk, &info, NULL, &sets[i]) != VK_SUCCESS)
            return nil;
    }
    VkPushConstantRange grid = {patches ? VK_SHADER_STAGE_TESSELLATION_CONTROL_BIT
                                        : VK_SHADER_STAGE_COMPUTE_BIT,
                                0, patches ? 96 : 48};
    VkPipelineLayoutCreateInfo info = {.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
                                       .setLayoutCount = count,
                                       .pSetLayouts = sets,
                                       .pushConstantRangeCount = compute || patches,
                                       .pPushConstantRanges = &grid};
    if (vkCreatePipelineLayout(gpu->vk, &info, NULL, &layout) != VK_SUCCESS)
        return nil;
    return self;
}
- (void)dealloc {
    if (layout)
        vkDestroyPipelineLayout(gpu->vk, layout, NULL);
    for (NSUInteger i = 0; i < 2; i++)
        if (sets[i])
            vkDestroyDescriptorSetLayout(gpu->vk, sets[i], NULL);
}
@end

@interface CUDescriptorPool : NSObject {
  @public
    CUDevice *gpu;
    VkDescriptorPool handle;
}
@end

@implementation CUDescriptorPool
- (instancetype)initWithDevice:(CUDevice *)device {
    if (!(self = [super init]))
        return nil;
    gpu = device;
    VkDescriptorPoolSize sizes[] = {{VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 512},
                                    {VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, 256},
                                    {VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, 512},
                                    {VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, 256},
                                    {VK_DESCRIPTOR_TYPE_SAMPLER, 256}};
    VkDescriptorPoolCreateInfo info = {.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
                                       .maxSets = 128,
                                       .poolSizeCount = sizeof sizes / sizeof *sizes,
                                       .pPoolSizes = sizes};
    if (vkCreateDescriptorPool(gpu->vk, &info, NULL, &handle) != VK_SUCCESS)
        return nil;
    return self;
}
- (void)dealloc {
    if (handle)
        vkDestroyDescriptorPool(gpu->vk, handle, NULL);
}
@end

@implementation CUEncoder {
    NSMutableArray<void (^)(VkCommandBuffer)> *writeBack;
    CUBuffer *zeroBuffer;
    CUSampler *defaultSampler;
    NSMutableDictionary<NSNumber *, CUTexture *> *zeroTextures;
}
- (instancetype)initWithCommandBuffer:(CUCommandBuffer *)commandBuffer {
    if (!(self = [super init]))
        return nil;
    cb = commandBuffer;
    return self;
}
- (id<MTLDevice>)device {
    return cb->gpu;
}
- (BOOL)reject:(NSString *)reason {
    [cb fail:reason];
    return NO;
}
- (void)insertDebugSignpost:(NSString *)string {
}
- (void)pushDebugGroup:(NSString *)string {
}
- (void)popDebugGroup {
}
- (void)useResource:(id<MTLResource>)resource usage:(MTLResourceUsage)usage {
    [cb track:resource write:(usage & MTLResourceUsageWrite) != 0];
}
- (void)useResources:(const id<MTLResource>[])resources
               count:(NSUInteger)count
               usage:(MTLResourceUsage)usage {
    for (NSUInteger i = 0; i < count; i++)
        [self useResource:resources[i] usage:usage];
}
- (void)useHeap:(id<MTLHeap>)heap {
    [cb keepAlive:heap];
}
- (void)useHeaps:(const id<MTLHeap>[])heaps count:(NSUInteger)count {
    for (NSUInteger i = 0; i < count; i++)
        [self useHeap:heaps[i]];
}
- (void)barrier {
    VkMemoryBarrier barrier = {.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
                               .srcAccessMask = VK_ACCESS_MEMORY_WRITE_BIT,
                               .dstAccessMask =
                                   VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT};
    vkCmdPipelineBarrier(cb->cmd, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
                         VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 1, &barrier, 0, NULL, 0, NULL);
}
- (void)endEncoding {
    [self barrier];
}

- (VkDescriptorSet)allocateSet:(VkDescriptorSetLayout)setLayout {
    VkDescriptorSet set = VK_NULL_HANDLE;
    for (int i = 0; i < 2; i++) {
        if (!pool) {
            pool = [[CUDescriptorPool alloc] initWithDevice:cb->gpu];
            if (!pool)
                break;
            [cb keepAlive:pool];
        }
        VkDescriptorSetAllocateInfo info = {.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
                                            .descriptorPool = pool->handle,
                                            .descriptorSetCount = 1,
                                            .pSetLayouts = &setLayout};
        VkResult result = vkAllocateDescriptorSets(cb->gpu->vk, &info, &set);
        if (result == VK_SUCCESS)
            return set;
        if (result != VK_ERROR_OUT_OF_POOL_MEMORY && result != VK_ERROR_FRAGMENTED_POOL)
            break;
        pool = nil;
    }
    return VK_NULL_HANDLE;
}

- (CUTexture *)zeroTexture:(CUBinding)b {
    NSNumber *key = @(b.textureType | (b.component << 8));
    if (zeroTextures[key])
        return zeroTextures[key];
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = b.textureType;
    d.pixelFormat = b.component == MTLDataTypeUInt  ? MTLPixelFormatRGBA8Uint
                    : b.component == MTLDataTypeInt ? MTLPixelFormatRGBA8Sint
                                                    : MTLPixelFormatRGBA8Unorm;
    d.storageMode = MTLStorageModePrivate;
    if (b.textureType == MTLTextureType2DMultisample ||
        b.textureType == MTLTextureType2DMultisampleArray)
        d.sampleCount = 4;
    CUTexture *texture = (CUTexture *)[self.device newTextureWithDescriptor:d];
    if (!texture)
        return nil;
    [cb track:texture write:YES];
    [self barrier];
    VkImageSubresourceRange range = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, texture->layers};
    VkClearColorValue clear = {0};
    vkCmdClearColorImage(cb->cmd, texture->image, VK_IMAGE_LAYOUT_GENERAL, &clear, 1, &range);
    [self barrier];
    if (!zeroTextures)
        zeroTextures = [NSMutableDictionary new];
    zeroTextures[key] = texture;
    return texture;
}

- (BOOL)rejectBinding:(CUBinding)b slot:(NSUInteger)slot reason:(NSString *)reason {
    return [self reject:[NSString stringWithFormat:@"Set %u binding %u slot %lu: %@", b.set,
                                                   b.binding, slot, reason]];
}

- (BOOL)bind:(CUPipelineLayout *)pipeline
        stage:(NSUInteger)stage
    resources:(CUBindings *)resources {
    CUShader *shader = pipeline->shaders[stage];
    if (!shader || !shader->bindingCount)
        return YES;
    VkDescriptorSet set = [self allocateSet:pipeline->sets[stage]];
    if (!set)
        return
            [self reject:[NSString stringWithFormat:@"Cannot allocate descriptor set %lu", stage]];
    VkPhysicalDeviceLimits *limits = &cb->gpu->properties.limits;
    for (NSUInteger i = 0; i < shader->bindingCount; i++) {
        CUBinding b = shader->bindings[i];
        uint32_t count = MAX(1, b.count);
        VkDescriptorBufferInfo bufferInfo[128];
        VkDescriptorImageInfo imageInfo[128];
        VkWriteDescriptorSet write = {.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
                                      .dstSet = set,
                                      .dstBinding = b.binding,
                                      .descriptorCount = count,
                                      .descriptorType = b.type};
        for (uint32_t j = 0; j < count; j++) {
            NSUInteger slot = (NSUInteger)b.index + j;
            switch (b.type) {
            case VK_DESCRIPTOR_TYPE_STORAGE_BUFFER:
            case VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER: {
                if (slot >= 32)
                    return [self rejectBinding:b slot:slot reason:@"buffer index out of range"];
                CUBuffer *buffer = resources->buffers[slot];
                if (!buffer) {
                    if (!zeroBuffer || zeroBuffer.length < b.size) {
                        zeroBuffer = (CUBuffer *)[self.device
                            newBufferWithLength:MAX(4096, b.size)
                                        options:MTLResourceStorageModeShared];
                        if (!zeroBuffer)
                            return [self rejectBinding:b
                                                  slot:slot
                                                reason:@"cannot allocate zero buffer"];
                        memset(zeroBuffer.contents, 0, zeroBuffer.length);
                    }
                    buffer = zeroBuffer;
                }
                if (!buffer || buffer->gpu != cb->gpu)
                    return [self rejectBinding:b slot:slot reason:@"wrong buffer device"];
                VkDeviceSize offset = buffer == zeroBuffer ? 0 : resources->offsets[slot];
                if (offset >= buffer.length)
                    return [self
                        rejectBinding:b
                                 slot:slot
                               reason:[NSString stringWithFormat:@"offset %llu outside %lu bytes",
                                                                 offset, buffer.length]];
                BOOL uniform = b.type == VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
                VkDeviceSize alignment = uniform ? limits->minUniformBufferOffsetAlignment
                                                 : limits->minStorageBufferOffsetAlignment;
                VkDeviceSize size =
                    MIN(buffer.length - offset,
                        uniform ? limits->maxUniformBufferRange : limits->maxStorageBufferRange);
                [cb track:buffer write:b.writable];
                if (offset % alignment) {
                    // Metal permits offsets that are not legal Vulkan descriptor offsets.
                    CUBuffer *scratch =
                        (CUBuffer *)[self.device newBufferWithLength:size
                                                             options:MTLResourceStorageModePrivate];
                    if (!scratch)
                        return [self rejectBinding:b
                                              slot:slot
                                            reason:@"cannot allocate aligned buffer"];
                    [cb keepAlive:scratch];
                    [self barrier];
                    VkBufferCopy copy = {offset, 0, size};
                    vkCmdCopyBuffer(cb->cmd, buffer->buffer, scratch->buffer, 1, &copy);
                    [self barrier];
                    if (b.writable) {
                        if (!writeBack)
                            writeBack = [NSMutableArray new];
                        CUBuffer *destination = buffer;
                        [writeBack addObject:^(VkCommandBuffer cmd) {
                          VkBufferCopy back = {0, offset, size};
                          vkCmdCopyBuffer(cmd, scratch->buffer, destination->buffer, 1, &back);
                        }];
                    }
                    offset = 0;
                    buffer = scratch;
                }
                bufferInfo[j] = (VkDescriptorBufferInfo){buffer->buffer, offset, size};
                write.pBufferInfo = bufferInfo;
                break;
            }
            case VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE:
            case VK_DESCRIPTOR_TYPE_STORAGE_IMAGE: {
                CUTexture *texture;
                if (b.embedded) {
                    CUBuffer *buffer = resources->buffers[b.bufferIndex];
                    NSUInteger base = resources->offsets[b.bufferIndex];
                    NSUInteger field = b.fieldOffset + j * sizeof(uint64_t);
                    if (buffer && buffer->gpu != cb->gpu)
                        return [self rejectBinding:b
                                              slot:b.bufferIndex
                                            reason:@"wrong buffer device"];
                    if (buffer &&
                        (base > buffer.length || field + sizeof(uint64_t) > buffer.length - base))
                        return [self rejectBinding:b
                                              slot:b.bufferIndex
                                            reason:@"texture outside argument buffer"];
                    texture = [buffer argumentTextureAtOffset:base + field];
                } else
                    texture = b.fetch ? (slot < 8 ? resources->fetch[slot] : nil)
                                      : (slot < 128 ? resources->textures[slot] : nil);
                if (!texture && !b.fetch)
                    texture = [self zeroTexture:b];
                if (!texture || texture->gpu != cb->gpu)
                    return [self rejectBinding:b
                                          slot:slot
                                        reason:texture ? @"wrong texture device" : @"no texture"];
                [cb track:texture write:b.writable];
                VkImageView view = b.type == VK_DESCRIPTOR_TYPE_STORAGE_IMAGE ? texture->attachment
                                                                              : texture->view;
                if (!view)
                    return [self rejectBinding:b slot:slot reason:@"no image view"];
                imageInfo[j] =
                    (VkDescriptorImageInfo){VK_NULL_HANDLE, view, VK_IMAGE_LAYOUT_GENERAL};
                write.pImageInfo = imageInfo;
                break;
            }
            case VK_DESCRIPTOR_TYPE_SAMPLER: {
                VkSampler handle = b.sampler;
                if (!handle) {
                    CUSampler *state = slot < 16 ? resources->samplers[slot] : nil;
                    if (!state) {
                        if (!defaultSampler)
                            defaultSampler = (CUSampler *)[self.device
                                newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
                        state = defaultSampler;
                    }
                    if (!state || state->gpu != cb->gpu)
                        return [self rejectBinding:b
                                              slot:slot
                                            reason:state ? @"wrong sampler device" : @"no sampler"];
                    handle = state->sampler;
                    [cb keepAlive:state];
                }
                imageInfo[j] = (VkDescriptorImageInfo){.sampler = handle};
                write.pImageInfo = imageInfo;
                break;
            }
            default:
                return [self rejectBinding:b slot:slot reason:@"unknown descriptor type"];
            }
        }
        vkUpdateDescriptorSets(cb->gpu->vk, 1, &write, 0, NULL);
    }
    vkCmdBindDescriptorSets(cb->cmd, pipeline->bindPoint, pipeline->layout, stage, 1, &set, 0,
                            NULL);
    return YES;
}
- (void)finishWrites {
    if (!writeBack.count)
        return;
    [self barrier];
    for (void (^copy)(VkCommandBuffer) in writeBack)
        copy(cb->cmd);
    [writeBack removeAllObjects];
    [self barrier];
}
@end

@interface CUComputeLayout : CUPipelineLayout {
    NSMutableDictionary<NSData *, NSValue *> *pipelines;
}
- (VkPipeline)pipelineFor:(const uint32_t *)size;
@end

@implementation CUComputeLayout
- (VkPipeline)pipelineFor:(const uint32_t *)size {
    NSData *key = [NSData dataWithBytes:size length:3 * sizeof(uint32_t)];
    @synchronized(self) {
        if (!pipelines)
            pipelines = [NSMutableDictionary new];
        VkPipeline pipeline = [pipelines[key] pointerValue];
        if (pipeline)
            return pipeline;
        VkSpecializationMapEntry map[] = {{0, 0, 4}, {1, 4, 4}, {2, 8, 4}};
        VkSpecializationInfo constants = {3, map, key.length, key.bytes};
        VkComputePipelineCreateInfo info = {
            .sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO,
            .layout = layout,
            .stage = {.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
                      .stage = VK_SHADER_STAGE_COMPUTE_BIT,
                      .module = shaders[0]->module,
                      .pName = shaders[0]->entry.UTF8String,
                      .pSpecializationInfo = &constants}};
        if (vkCreateComputePipelines(gpu->vk, VK_NULL_HANDLE, 1, &info, NULL, &pipeline) !=
            VK_SUCCESS)
            return VK_NULL_HANDLE;
        pipelines[key] = [NSValue valueWithPointer:pipeline];
        return pipeline;
    }
}
- (void)dealloc {
    for (NSValue *value in pipelines.allValues)
        vkDestroyPipeline(gpu->vk, value.pointerValue, NULL);
}
@end

@interface CUComputePipeline : NSObject <MTLComputePipelineState> {
  @public
    CUDevice *gpu;
    CUFunction *function;
    MTLComputePipelineDescriptor *descriptor;
    NSMutableDictionary<NSData *, CUComputeLayout *> *layouts;
}
- (CUComputeLayout *)layoutFor:(const uint32_t *)lengths error:(NSError **)error;
@end

@implementation CUComputePipeline
- (id<MTLDevice>)device {
    return gpu;
}
- (NSString *)label {
    return descriptor.label;
}
- (NSUInteger)maxTotalThreadsPerThreadgroup {
    NSUInteger limit = gpu->properties.limits.maxComputeWorkGroupInvocations;
    return descriptor.maxTotalThreadsPerThreadgroup
               ? MIN(limit, descriptor.maxTotalThreadsPerThreadgroup)
               : limit;
}
- (NSUInteger)threadExecutionWidth {
    return 32;
}
- (NSUInteger)staticThreadgroupMemoryLength {
    return 0;
}
- (BOOL)supportIndirectCommandBuffers {
    return NO;
}
- (CUComputeLayout *)layoutFor:(const uint32_t *)lengths error:(NSError **)error {
    NSData *key = [NSData dataWithBytes:lengths length:32 * sizeof(uint32_t)];
    @synchronized(self) {
        if (layouts[key])
            return layouts[key];
        CUShader *shader = [function shaderWithThreads:MTLSizeMake(0, 0, 0)
                                               lengths:lengths
                                               stageIn:descriptor.stageInputDescriptor
                                                 error:error];
        if (!shader)
            return nil;
        CUComputeLayout *layout =
            [[CUComputeLayout alloc] initWithDevice:gpu
                                             shader:shader
                                           fragment:nil
                                         firstStage:VK_SHADER_STAGE_COMPUTE_BIT];
        if (!layout)
            return CUShaderError(error, @"Cannot create compute pipeline layout");
        layouts[key] = layout;
        return layout;
    }
}
@end

@implementation CUDevice (Compute)
- (id<MTLComputePipelineState>)
    newComputePipelineStateWithDescriptor:(MTLComputePipelineDescriptor *)descriptor
                                  options:(MTLPipelineOption)options
                               reflection:(MTLAutoreleasedComputePipelineReflection *)reflection
                                    error:(NSError **)error {
    if (error)
        *error = nil;
    CUComputePipeline *state = [CUComputePipeline new];
    state->gpu = self;
    state->function = CUGetFunction(descriptor.computeFunction, error);
    if (!state->function)
        return nil;
    if (@available(macOS 11.0, *)) {
        if ([descriptor respondsToSelector:@selector(linkedFunctions)]) {
            state->function = CULinkFunction(state->function, descriptor.linkedFunctions, error);
            if (!state->function)
                return nil;
        }
    }
    state->descriptor = [descriptor copy];
    state->layouts = [NSMutableDictionary new];
    uint32_t lengths[32] = {0};
    if (![state layoutFor:lengths error:error])
        return nil;
    if (reflection)
        *reflection = CUComputeReflection(state->function);
    return state;
}
// Tahoe's QuartzCore uses this selector for the backdrop luminance pipeline.
- (id<MTLComputePipelineState>)newComputePipelineStateWithDescriptor:
                                   (MTLComputePipelineDescriptor *)descriptor
                                                               error:(NSError **)error {
    return [self newComputePipelineStateWithDescriptor:descriptor
                                               options:0
                                            reflection:NULL
                                                 error:error];
}
- (id<MTLComputePipelineState>)
    newComputePipelineStateWithFunction:(id<MTLFunction>)function
                                options:(MTLPipelineOption)options
                             reflection:(MTLAutoreleasedComputePipelineReflection *)reflection
                                  error:(NSError **)error {
    MTLComputePipelineDescriptor *descriptor = [MTLComputePipelineDescriptor new];
    descriptor.computeFunction = function;
    return [self newComputePipelineStateWithDescriptor:descriptor
                                               options:options
                                            reflection:reflection
                                                 error:error];
}
- (id<MTLComputePipelineState>)newComputePipelineStateWithFunction:(id<MTLFunction>)function
                                                             error:(NSError **)error {
    return [self newComputePipelineStateWithFunction:function
                                             options:0
                                          reflection:NULL
                                               error:error];
}
- (void)newComputePipelineStateWithFunction:(id<MTLFunction>)function
                          completionHandler:(MTLNewComputePipelineStateCompletionHandler)handler {
    [self newComputePipelineStateWithFunction:function
                                      options:0
                            completionHandler:^(id<MTLComputePipelineState> state,
                                                MTLComputePipelineReflection *reflection,
                                                NSError *error) {
                              handler(state, error);
                            }];
}
- (void)newComputePipelineStateWithFunction:(id<MTLFunction>)function
                                    options:(MTLPipelineOption)options
                          completionHandler:
                              (MTLNewComputePipelineStateWithReflectionCompletionHandler)handler {
    MTLComputePipelineDescriptor *descriptor = [MTLComputePipelineDescriptor new];
    descriptor.computeFunction = function;
    [self newComputePipelineStateWithDescriptor:descriptor
                                        options:options
                              completionHandler:handler];
}
- (void)newComputePipelineStateWithDescriptor:(MTLComputePipelineDescriptor *)descriptor
                                      options:(MTLPipelineOption)options
                            completionHandler:
                                (MTLNewComputePipelineStateWithReflectionCompletionHandler)handler {
    MTLComputePipelineDescriptor *copy = [descriptor copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSError *error = nil;
      MTLComputePipelineReflection *reflection = nil;
      id state = [self newComputePipelineStateWithDescriptor:copy
                                                     options:options
                                                  reflection:&reflection
                                                       error:&error];
      handler(state, reflection, error);
    });
}
@end

@implementation CUComputeEncoder {
    CUComputePipeline *state;
    uint64_t traceID;
    CUBindings *bindings;
    uint32_t lengths[32];
    MTLRegion stageIn;
}
- (instancetype)initWithCommandBuffer:(CUCommandBuffer *)commandBuffer {
    if (!(self = [super initWithCommandBuffer:commandBuffer]))
        return nil;
    static _Atomic uint64_t nextTraceID;
    traceID = ++nextTraceID;
    bindings = [CUBindings new];
    return self;
}
- (uint64_t)globalTraceObjectID {
    return traceID;
}
- (MTLDispatchType)dispatchType {
    return MTLDispatchTypeSerial;
}
- (void)setComputePipelineState:(id<MTLComputePipelineState>)pipeline {
    state = (CUComputePipeline *)pipeline;
}
- (void)setThreadgroupMemoryLength:(NSUInteger)length atIndex:(NSUInteger)slot {
    if (slot >= 32 || length > cb->gpu->properties.limits.maxComputeSharedMemorySize)
        return [cb fail:@"Invalid threadgroup memory reservation"];
    lengths[slot] = length;
}
- (void)setStageInRegion:(MTLRegion)region {
    stageIn = region;
}
- (void)memoryBarrierWithScope:(MTLBarrierScope)scope {
    [self barrier];
}
- (void)memoryBarrierWithResources:(const id<MTLResource>[])resources count:(NSUInteger)count {
    [self barrier];
}
- (void)updateFence:(id<MTLFence>)fence {
    [self barrier];
}
- (void)waitForFence:(id<MTLFence>)fence {
    [self barrier];
}

- (void)setBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)slot {
    if (slot >= 32)
        return [cb fail:@"Invalid buffer index"];
    bindings->buffers[slot] = (CUBuffer *)buffer;
    bindings->offsets[slot] = offset;
}
- (void)setBufferOffset:(NSUInteger)offset atIndex:(NSUInteger)slot {
    if (slot >= 32)
        return [cb fail:@"Invalid buffer index"];
    bindings->offsets[slot] = offset;
}
- (void)setBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)slot {
    id<MTLBuffer> buffer = [self.device newBufferWithBytes:bytes
                                                    length:length
                                                   options:MTLResourceStorageModeShared];
    if (!buffer)
        return [cb fail:@"Cannot allocate inline bytes"];
    [self setBuffer:buffer offset:0 atIndex:slot];
}
- (void)setTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)slot {
    if (slot >= 128)
        return [cb fail:@"Invalid texture index"];
    bindings->textures[slot] = (CUTexture *)texture;
}
- (void)setSamplerState:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)slot {
    if (slot >= 16)
        return [cb fail:@"Invalid sampler index"];
    bindings->samplers[slot] = (CUSampler *)sampler;
}
- (void)setSamplerState:(id<MTLSamplerState>)sampler
            lodMinClamp:(float)low
            lodMaxClamp:(float)high
                atIndex:(NSUInteger)slot {
    [self setSamplerState:[(CUSampler *)sampler clampMin:low max:high] atIndex:slot];
}
- (void)setSamplerStates:(const id<MTLSamplerState>[])states
            lodMinClamps:(const float[])low
            lodMaxClamps:(const float[])high
               withRange:(NSRange)range {
    for (NSUInteger i = 0; i < range.length; i++)
        [self setSamplerState:states[i]
                  lodMinClamp:low[i]
                  lodMaxClamp:high[i]
                      atIndex:range.location + i];
}
- (void)setSamplerStates:(const id<MTLSamplerState>[])states withRange:(NSRange)range {
    for (NSUInteger i = 0; i < range.length; i++)
        [self setSamplerState:states[i] atIndex:range.location + i];
}
- (void)setTextures:(const id<MTLTexture>[])textures withRange:(NSRange)range {
    for (NSUInteger i = 0; i < range.length; i++)
        [self setTexture:textures[i] atIndex:range.location + i];
}
- (void)setBuffers:(const id<MTLBuffer>[])buffers
           offsets:(const NSUInteger[])offsets
         withRange:(NSRange)range {
    for (NSUInteger i = 0; i < range.length; i++)
        [self setBuffer:buffers[i] offset:offsets[i] atIndex:range.location + i];
}

- (void)dispatchThreadgroups:(MTLSize)groups threadsPerThreadgroup:(MTLSize)threads {
    [self dispatch:groups threads:threads exact:NO indirect:nil offset:0];
}
- (void)dispatchThreads:(MTLSize)grid threadsPerThreadgroup:(MTLSize)threads {
    [self dispatch:grid threads:threads exact:YES indirect:nil offset:0];
}
- (void)dispatchThreadgroupsWithIndirectBuffer:(id<MTLBuffer>)buffer
                          indirectBufferOffset:(NSUInteger)offset
                         threadsPerThreadgroup:(MTLSize)threads {
    if (!buffer || offset > buffer.length || buffer.length - offset < 12 || (offset & 3))
        return [cb fail:@"Invalid indirect dispatch"];
    [self dispatch:MTLSizeMake(1, 1, 1)
           threads:threads
             exact:NO
          indirect:(CUBuffer *)buffer
            offset:offset];
}
- (void)dispatch:(MTLSize)grid
         threads:(MTLSize)threads
           exact:(BOOL)exact
        indirect:(CUBuffer *)indirect
          offset:(NSUInteger)offset {
    if (!grid.width || !grid.height || !grid.depth)
        return;
    if (!state || state->gpu != cb->gpu)
        return [cb fail:@"Missing compute pipeline"];
    VkPhysicalDeviceLimits *limits = &cb->gpu->properties.limits;
    NSUInteger extent[] = {grid.width, grid.height, grid.depth},
               group[] = {threads.width, threads.height, threads.depth};
    uint32_t push[12] = {0}, full[3], remainder[3];
    for (int i = 0; i < 3; i++) {
        if (!group[i] || group[i] > limits->maxComputeWorkGroupSize[i] || extent[i] > UINT32_MAX)
            return [cb fail:@"Invalid compute dimensions"];
        NSUInteger total = exact ? extent[i] : extent[i] * group[i];
        full[i] = total / group[i];
        remainder[i] = total % group[i];
        if (total > UINT32_MAX || full[i] > limits->maxComputeWorkGroupCount[i])
            return [cb fail:@"Compute grid too large"];
        // In the translator's kernel_grid ABI, bit 31 requests NumWorkgroups from the GPU.
        push[i] = indirect ? 0x80000000u | group[i] : total;
        push[9 + i] = indirect ? 0x80000000u : full[i] + (remainder[i] != 0);
    }
    if (threads.width * threads.height * threads.depth > state.maxTotalThreadsPerThreadgroup)
        return [cb fail:@"Threadgroup too large"];
    CUComputeLayout *variant = [state layoutFor:lengths error:NULL];
    if (!variant || ![self bind:variant stage:0 resources:bindings])
        return [cb fail:@"Cannot bind compute resources"];
    [cb keepAlive:variant];
    // A Metal non-uniform grid has up to eight rectangular regions with distinct local sizes.
    for (unsigned mask = 0; mask < 8; mask++) {
        uint32_t local[3], counts[3];
        NSUInteger origins[] = {stageIn.origin.x, stageIn.origin.y, stageIn.origin.z};
        for (int i = 0; i < 3; i++) {
            BOOL tail = (mask & (1u << i)) != 0;
            local[i] = tail ? remainder[i] : group[i];
            counts[i] = tail ? (remainder[i] != 0) : full[i];
            push[6 + i] = tail ? full[i] : 0;
            push[3 + i] = push[6 + i] * group[i] + origins[i];
        }
        if (!counts[0] || !counts[1] || !counts[2])
            continue;
        VkPipeline handle = [variant pipelineFor:local];
        if (!handle)
            return [cb fail:@"Cannot create compute pipeline"];
        vkCmdBindPipeline(cb->cmd, VK_PIPELINE_BIND_POINT_COMPUTE, handle);
        vkCmdPushConstants(cb->cmd, variant->layout, VK_SHADER_STAGE_COMPUTE_BIT, 0, sizeof push,
                           push);
        if (indirect) {
            [cb track:indirect write:NO];
            vkCmdDispatchIndirect(cb->cmd, indirect->buffer, offset);
        } else {
            vkCmdDispatch(cb->cmd, counts[0], counts[1], counts[2]);
        }
    }
    [self finishWrites];
    [self barrier];
}
@end
