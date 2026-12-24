// SPDX-License-Identifier: GPL-3.0-only
// https://developer.apple.com/documentation/metal/mtlcommandbuffer
// https://docs.vulkan.org/spec/latest/chapters/synchronization.html
#import "Queue.h"
#import "Render.h"
#import "Texture.h"
#import <os/log.h>

@interface CUEvent : NSObject <MTLSharedEvent, MTLFence>
@property(strong) id<MTLDevice> device;
@property(copy) NSString *label;
@end

@implementation CUEvent {
    NSCondition *_condition;
    uint64_t _value;
    NSMutableArray<BOOL (^)(uint64_t)> *_listeners;
}

- (instancetype)init {
    if ((self = [super init])) {
        _condition = [NSCondition new];
        _listeners = [NSMutableArray array];
    }
    return self;
}

- (uint64_t)signaledValue {
    [_condition lock];
    uint64_t value = _value;
    [_condition unlock];
    return value;
}

- (void)setSignaledValue:(uint64_t)value {
    [_condition lock];
    if (value > _value) {
        _value = value;
        for (BOOL (^listener)(uint64_t) in [_listeners copy]) {
            if (listener(value))
                [_listeners removeObjectIdenticalTo:listener];
        }
        [_condition broadcast];
    }
    [_condition unlock];
}

- (BOOL)waitUntilSignaledValue:(uint64_t)value timeoutMS:(uint64_t)ms {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:ms / 1000.0];
    [_condition lock];
    while (_value < value && [_condition waitUntilDate:limit]) {
    }
    BOOL done = _value >= value;
    [_condition unlock];
    return done;
}

- (void)notifyListener:(MTLSharedEventListener *)listener
               atValue:(uint64_t)value
                 block:(MTLSharedEventNotificationBlock)block {
    if (strstr(getprogname(), "WebContent") && value <= 3)
        os_log(OS_LOG_DEFAULT, "Cuprum: local listener %llu", value);
    __weak CUEvent *event = self;
    BOOL (^notify)(uint64_t) = ^BOOL(uint64_t current) {
      if (current < value)
          return NO;
      CUEvent *source = event;
      dispatch_async(listener.dispatchQueue, ^{
        block(source, current);
      });
      return YES;
    };
    [_condition lock];
    if (!notify(_value))
        [_listeners addObject:notify];
    [_condition unlock];
}

- (MTLSharedEventHandle *)newSharedEventHandle {
    return nil;
}
@end

// A reservation owns the command buffer only after commit. Dropping a buffer
// before commit therefore releases its place without blocking the queue.
@interface CUReservation : NSObject
@property(strong) CUCommandBuffer *committed;
@end
@implementation CUReservation
@end

@class MTLCommandQueueDescriptor;
@protocol CUQueueLimits
@property(readonly) NSUInteger maxCommandBufferCount;
@end

@interface CUCommandQueue : NSObject <MTLCommandQueue> {
  @public
    NSMutableArray<CUReservation *> *pending;
    dispatch_queue_t work, callbacks;
    dispatch_semaphore_t capacity;
}
@property(copy) NSString *label;
@property(strong) id<MTLDevice> device;
- (instancetype)initWithDevice:(CUDevice *)device limit:(NSUInteger)limit;
- (void)drain;
@end

// An event separates two submissions so an intervening wait never holds
// the Vulkan queue lock, and a signal cannot overtake its CPU write-back.
@interface CUBatch : NSObject {
  @public
    VkCommandBuffer upload, commands;
    NSMutableSet<CUResource *> *resources, *writes, *overwrites;
    NSMutableArray<CUDisplayCopy *> *copies;
    dispatch_block_t event;
}
@end
@implementation CUBatch
@end

@interface CUCommandBuffer ()
@property NSUInteger protectionOptions;
@property pid_t responsibleProcess;
@property MTLCommandBufferStatus status;
@property(strong) NSError *error;
@property BOOL retainedReferences;
@property MTLCommandBufferErrorOption errorOptions API_AVAILABLE(macos(11.0));
@property CFTimeInterval kernelStartTime, kernelEndTime, GPUStartTime, GPUEndTime;
- (instancetype)initWithQueue:(CUCommandQueue *)queue;
- (void)submit;
@end

@implementation CUCommandQueue
- (instancetype)initWithDevice:(CUDevice *)device limit:(NSUInteger)limit {
    if (!limit || limit > LONG_MAX)
        return nil;
    if ((self = [super init])) {
        _device = device;
        pending = [NSMutableArray array];
        capacity = dispatch_semaphore_create(limit);
        work = dispatch_queue_create("org.quickemu.cuprum.submit", DISPATCH_QUEUE_SERIAL);
        [self setCompletionQueue:nil];
    }
    return self;
}

// QuartzCore sends both hints. Venus has one submission queue with fixed priority.
- (void)setSubmissionQueue:(dispatch_queue_t)target {
}
- (void)setGPUPriority:(NSUInteger)priority {
}

- (void)setCompletionQueue:(dispatch_queue_t)target {
    @synchronized(self) {
        callbacks = dispatch_queue_create_with_target("org.quickemu.cuprum.handlers",
                                                      DISPATCH_QUEUE_SERIAL, target);
        dispatch_queue_set_specific(callbacks, (__bridge void *)self, (__bridge void *)self, NULL);
    }
}

- (void)drain {
    while (pending.firstObject.committed) {
        CUCommandBuffer *buffer = pending.firstObject.committed;
        [pending removeObjectAtIndex:0];
        [buffer submit];
    }
}

- (id<MTLCommandBuffer>)commandBuffer {
    return [[CUCommandBuffer alloc] initWithQueue:self];
}

- (id<MTLCommandBuffer>)newCommandBuffer {
    return [self commandBuffer];
}

- (id<MTLCommandBuffer>)commandBufferWithUnretainedReferences {
    CUCommandBuffer *buffer = (CUCommandBuffer *)[self commandBuffer];
    buffer.retainedReferences = NO;
    return buffer;
}

- (id<MTLCommandBuffer>)commandBufferWithDescriptor:(MTLCommandBufferDescriptor *)descriptor
    API_AVAILABLE(macos(11.0)) {
    CUCommandBuffer *buffer = (CUCommandBuffer *)[self commandBuffer];
    buffer.retainedReferences = descriptor.retainedReferences;
    buffer.errorOptions = descriptor.errorOptions;
    return buffer;
}

- (void)insertDebugCaptureBoundary {
}
@end

@implementation CUDevice (Queue)
- (id<MTLCommandQueue>)newCommandQueue {
    return [self newCommandQueueWithMaxCommandBufferCount:64];
}

- (id<MTLCommandQueue>)newCommandQueueWithMaxCommandBufferCount:(NSUInteger)count {
    return [[CUCommandQueue alloc] initWithDevice:self limit:count];
}

- (id<MTLCommandQueue>)newCommandQueueWithDescriptor:(MTLCommandQueueDescriptor *)descriptor {
    NSUInteger limit = [(id<CUQueueLimits>)descriptor maxCommandBufferCount];
    return limit && limit <= LONG_MAX ? [self newCommandQueueWithMaxCommandBufferCount:limit]
                                      : [self newCommandQueue];
}

- (id<MTLEvent>)newEvent {
    CUEvent *event = [CUEvent new];
    event.device = self;
    return event;
}

- (id<MTLFence>)newFence {
    return (id<MTLFence>)[self newEvent];
}

- (id<MTLSharedEvent>)newSharedEvent {
    static dispatch_once_t once;
    static BOOL local;
    dispatch_once(&once, ^{
      if (CUDarwinVersion() == 21 && strstr(getprogname(), "WebContent")) {
          id<MTLSharedEvent> probe = [super newSharedEvent];
          probe.signaledValue = 1;
          local = probe.signaledValue != 1;
          os_log(OS_LOG_DEFAULT, "Cuprum: using local events: %d", local);
      }
    });
    if (!local) {
        id<MTLSharedEvent> native = [super newSharedEvent];
        if (native)
            return native;
    }
    return (id<MTLSharedEvent>)[self newEvent];
}
@end

@implementation CUCommandBuffer {
    CUCommandQueue *_queue;
    CUReservation *_reservation;
    BOOL _hasSlot;
    VkCommandPool _pool;
    NSMutableArray<CUBatch *> *_batches;
    NSMutableArray *_retained;
    NSMutableDictionary *_userDictionary;
    NSMutableArray<MTLCommandBufferHandler> *_scheduled, *_completed;
    dispatch_queue_t _delivery;
    NSCondition *_progress;
    BOOL _scheduledDone, _completedDone, _writesSurface;
}

- (instancetype)initWithQueue:(CUCommandQueue *)queue {
    if ((self = [super init])) {
        _queue = queue;
        gpu = (CUDevice *)queue.device;
        _retainedReferences = YES;
        _retained = [NSMutableArray array];
        _batches = [NSMutableArray array];
        _scheduled = [NSMutableArray array];
        _completed = [NSMutableArray array];
        _progress = [NSCondition new];
        dispatch_semaphore_wait(queue->capacity, DISPATCH_TIME_FOREVER);
        _hasSlot = YES;
        VkCommandPoolCreateInfo info = {.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
                                        .flags = VK_COMMAND_POOL_CREATE_TRANSIENT_BIT,
                                        .queueFamilyIndex = gpu->family};
        if (vkCreateCommandPool(gpu->vk, &info, NULL, &_pool) != VK_SUCCESS || ![self startBatch])
            return nil;
    }
    return self;
}

- (void)dealloc {
    if (_reservation) {
        @synchronized(_queue) {
            [_queue->pending removeObjectIdenticalTo:_reservation];
            [_queue drain];
        }
    }
    if (_pool)
        vkDestroyCommandPool(gpu->vk, _pool, NULL);
    if (_hasSlot)
        dispatch_semaphore_signal(_queue->capacity);
}

// Metal Performance Shaders stores its encoder state on the command buffer.
- (NSMutableDictionary *)userDictionary {
    @synchronized(self) {
        if (!_userDictionary)
            _userDictionary = [NSMutableDictionary new];
        return _userDictionary;
    }
}

- (BOOL)startBatch {
    VkCommandBufferAllocateInfo info = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
                                        .commandPool = _pool,
                                        .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
                                        .commandBufferCount = 2};
    VkCommandBuffer pair[2];
    VkCommandBufferBeginInfo begin = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
                                      .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT};
    if (vkAllocateCommandBuffers(gpu->vk, &info, pair) != VK_SUCCESS ||
        vkBeginCommandBuffer(pair[0], &begin) != VK_SUCCESS ||
        vkBeginCommandBuffer(pair[1], &begin) != VK_SUCCESS) {
        [self fail:@"Could not begin a Vulkan command buffer"];
        cmd = VK_NULL_HANDLE;
        return NO;
    }
    CUBatch *batch = [CUBatch new];
    batch->upload = pair[0];
    batch->commands = cmd = pair[1];
    batch->resources = [NSMutableSet set];
    batch->writes = [NSMutableSet set];
    batch->overwrites = [NSMutableSet set];
    batch->copies = [NSMutableArray array];
    [_batches addObject:batch];
    return YES;
}

- (id<MTLDevice>)device {
    return gpu;
}
- (id<MTLCommandQueue>)commandQueue {
    return _queue;
}
- (id<MTLLogContainer>)logs API_AVAILABLE(macos(11.0)) {
    return nil;
}
- (void)pushDebugGroup:(NSString *)name {
}
- (void)popDebugGroup {
}

- (void)keepAlive:(id)object {
    if (object)
        [_retained addObject:object];
}

- (void)track:(id)object write:(BOOL)write {
    if (![object isKindOfClass:CUResource.class] || ((CUResource *)object)->gpu != gpu) {
        [self fail:@"Invalid command buffer resource"];
        return;
    }
    if ([object isKindOfClass:CUTexture.class]) {
        CUTexture *storage = [(CUTexture *)object storage];
        if (object != storage)
            [self keepAlive:object];
        object = storage;
        _writesSurface |= write && storage->surface;
    }
    CUBatch *batch = _batches.lastObject;
    [batch->resources addObject:object];
    if (write)
        [batch->writes addObject:object];
}

- (void)overwrite:(CUTexture *)texture {
    CUBatch *batch = _batches.lastObject;
    CUTexture *storage = texture.storage;
    if (storage && ![batch->resources containsObject:storage])
        [batch->overwrites addObject:storage];
    [self track:texture write:YES];
}

- (void)fail:(NSString *)message {
    if (!self.error && strstr(getprogname(), "WebContent"))
        os_log_error(OS_LOG_DEFAULT, "Cuprum: command failed: %{public}@", message);
    if (!self.error)
        self.error = [NSError errorWithDomain:MTLCommandBufferErrorDomain
                                         code:MTLCommandBufferErrorInternal
                                     userInfo:@{NSLocalizedDescriptionKey : message}];
}

- (id<MTLBlitCommandEncoder>)blitCommandEncoder {
    return cmd ? [[CUBlit alloc] initWithCommandBuffer:self] : nil;
}

- (id<MTLBlitCommandEncoder>)blitCommandEncoderWithDescriptor:(MTLBlitPassDescriptor *)descriptor
    API_AVAILABLE(macos(11.0)) {
    return [self blitCommandEncoder];
}

- (id<MTLComputeCommandEncoder>)computeCommandEncoder {
    return cmd ? [[CUComputeEncoder alloc] initWithCommandBuffer:self] : nil;
}

- (id<MTLComputeCommandEncoder>)computeCommandEncoderWithDescriptor:
    (MTLComputePassDescriptor *)descriptor API_AVAILABLE(macos(11.0)) {
    return [self computeCommandEncoder];
}

- (id<MTLComputeCommandEncoder>)computeCommandEncoderWithDispatchType:(MTLDispatchType)type {
    return [self computeCommandEncoder];
}

- (id<MTLRenderCommandEncoder>)renderCommandEncoderWithDescriptor:
    (MTLRenderPassDescriptor *)descriptor {
    return cmd ? [[CURenderEncoder alloc] initWithCommandBuffer:self descriptor:descriptor] : nil;
}

- (void)encodeSignalEvent:(id<MTLEvent>)event value:(uint64_t)value {
    if (strstr(getprogname(), "WebContent") && value <= 3)
        os_log(OS_LOG_DEFAULT, "Cuprum: encoding %{public}@ %llu", [event class], value);
    _batches.lastObject->event = ^{
      [(id<MTLSharedEvent>)event setSignaledValue:value];
      if (strstr(getprogname(), "WebContent") && value <= 3)
          os_log(OS_LOG_DEFAULT, "Cuprum: signalled %llu",
                 [(id<MTLSharedEvent>)event signaledValue]);
    };
    [self startBatch];
}

- (void)encodeWaitForEvent:(id<MTLEvent>)event value:(uint64_t)value {
    _batches.lastObject->event = ^{
      id<MTLSharedEvent> shared = (id<MTLSharedEvent>)event;
      if (shared.signaledValue >= value)
          return;
      dispatch_semaphore_t ready = dispatch_semaphore_create(0);
      MTLSharedEventListener *listener = [MTLSharedEventListener new];
      [shared notifyListener:listener
                     atValue:value
                       block:^(id<MTLSharedEvent> source, uint64_t current) {
                         dispatch_semaphore_signal(ready);
                       }];
      dispatch_semaphore_wait(ready, DISPATCH_TIME_FOREVER);
    };
    [self startBatch];
}

- (void)addCompletedHandler:(MTLCommandBufferHandler)handler {
    [_completed addObject:[handler copy]];
}

- (void)addScheduledHandler:(MTLCommandBufferHandler)handler {
    [_scheduled addObject:[handler copy]];
}

- (void)presentDrawable:(id<MTLDrawable>)drawable {
    [self addScheduledHandler:^(id<MTLCommandBuffer> buffer) {
      if (!buffer.error)
          [drawable present];
    }];
}

- (void)presentDrawable:(id<MTLDrawable>)drawable atTime:(CFTimeInterval)time {
    [self addScheduledHandler:^(id<MTLCommandBuffer> buffer) {
      if (!buffer.error)
          [drawable presentAtTime:time];
    }];
}

- (void)presentDrawable:(id<MTLDrawable>)drawable afterMinimumDuration:(CFTimeInterval)duration {
    [self addScheduledHandler:^(id<MTLCommandBuffer> buffer) {
      if (buffer.error)
          return;
      if (@available(macOS 10.15.4, *))
          [drawable presentAfterMinimumDuration:duration];
      else
          [drawable present];
    }];
}

- (void)enqueue {
    @synchronized(_queue) {
        if (self.status != MTLCommandBufferStatusNotEnqueued)
            return;
        _reservation = [CUReservation new];
        [_queue->pending addObject:_reservation];
        self.status = MTLCommandBufferStatusEnqueued;
    }
}

- (void)commit {
    @synchronized(_queue) {
        if (self.status >= MTLCommandBufferStatusCommitted)
            return;
        [self enqueue];
        self.status = MTLCommandBufferStatusCommitted;
        for (CUBatch *batch in _batches)
            for (CUResource *resource in batch->resources)
                [resource beginUse:[batch->writes containsObject:resource]];
        _reservation.committed = self;
        _reservation = nil;
        [_queue drain];
    }
}

- (void)commitAndHold {
    [self commit];
}

- (void)commitAndWaitUntilSubmitted {
    [self commit];
    [self waitUntilScheduled];
}

- (void)waitUntilScheduled {
    BOOL nested = dispatch_get_specific((__bridge void *)_queue) != NULL;
    [_progress lock];
    while (nested ? self.status < MTLCommandBufferStatusScheduled : !_scheduledDone)
        [_progress wait];
    [_progress unlock];
}

- (void)waitUntilCompleted {
    BOOL nested = dispatch_get_specific((__bridge void *)_queue) != NULL;
    [_progress lock];
    while (nested ? self.status < MTLCommandBufferStatusCompleted : !_completedDone)
        [_progress wait];
    [_progress unlock];
}

// Handlers may wait on later work from the same queue. Keep fence waits on
// the submit queue and let nested waits observe progress before callbacks.
- (void)publish:(MTLCommandBufferStatus)status {
    BOOL scheduled = status == MTLCommandBufferStatusScheduled;
    [_progress lock];
    self.status = status;
    [_progress broadcast];
    [_progress unlock];
    dispatch_async(_delivery, ^{
      NSMutableArray *handlers = scheduled ? self->_scheduled : self->_completed;
      for (MTLCommandBufferHandler handler in handlers)
          handler(self);
      [handlers removeAllObjects];
      [self->_progress lock];
      if (scheduled)
          self->_scheduledDone = YES;
      else
          self->_completedDone = YES;
      [self->_progress broadcast];
      [self->_progress unlock];
    });
}

- (VkResult)execute:(CUBatch *)batch {
    for (CUResource *resource in batch->resources) {
        BOOL ok = [batch->overwrites containsObject:resource]
                      ? [(CUTexture *)resource prepareOverwrite:batch->upload]
                      : [resource prepare:batch->upload];
        if (!ok) {
            [self fail:@"Could not prepare a Metal resource"];
            return VK_ERROR_INITIALIZATION_FAILED;
        }
    }
    VkMemoryBarrier memory = {.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
                              .srcAccessMask = VK_ACCESS_MEMORY_WRITE_BIT,
                              .dstAccessMask =
                                  VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT};
    vkCmdPipelineBarrier(batch->upload, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
                         VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 1, &memory, 0, NULL, 0, NULL);
    vkCmdPipelineBarrier(batch->commands, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
                         VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 1, &memory, 0, NULL, 0, NULL);
    for (CUResource *resource in batch->writes)
        [resource writeBack:batch->commands];
    for (CUDisplayCopy *copy in batch->copies)
        if (![copy encode:batch->commands]) {
            [self fail:@"Could not encode the scanout copy"];
            return VK_ERROR_INITIALIZATION_FAILED;
        }
    memory.dstAccessMask = VK_ACCESS_HOST_READ_BIT;
    vkCmdPipelineBarrier(batch->commands, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
                         VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &memory, 0, NULL, 0, NULL);
    VkResult result = vkEndCommandBuffer(batch->upload);
    if (result == VK_SUCCESS)
        result = vkEndCommandBuffer(batch->commands);
    if (result != VK_SUCCESS)
        return result;
    VkCommandBuffer buffers[] = {batch->upload, batch->commands};
    VkSubmitInfo submit = {.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
                           .commandBufferCount = 2,
                           .pCommandBuffers = buffers};
    VkFenceCreateInfo info = {.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
    VkFence fence;
    result = vkCreateFence(gpu->vk, &info, NULL, &fence);
    if (result != VK_SUCCESS)
        return result;
    result = vkQueueSubmit(gpu->queue, 1, &submit, fence);
    if (result == VK_SUCCESS) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
          os_log(OS_LOG_DEFAULT, "Cuprum: %{public}s submitted to %{public}s", getprogname(),
                 self->gpu->properties.deviceName);
        });
        if (!self.GPUStartTime) {
            self.kernelEndTime = self.GPUStartTime = NSProcessInfo.processInfo.systemUptime;
            // WindowServer may read a surface from the scheduled callback.
            if (!_writesSurface)
                [self publish:MTLCommandBufferStatusScheduled];
        }
        uint64_t probes, elapsed;
        result = vn_macos_wait_for_fence_timed(gpu->vk, fence, &probes, &elapsed);
        if (result != VK_SUCCESS && result != VK_ERROR_DEVICE_LOST)
            vkQueueWaitIdle(gpu->queue);
    }
    vkDestroyFence(gpu->vk, fence, NULL);
    return result;
}

- (void)run {
    self.kernelStartTime = NSProcessInfo.processInfo.systemUptime;
    for (CUBatch *batch in _batches) {
        [gpu->queueLock lock];
        if (!self.error) {
            VkResult result = [self execute:batch];
            if (result == VK_SUCCESS) {
                for (CUResource *resource in batch->writes)
                    if (![resource finishWrite])
                        [self fail:@"Could not write back a Metal resource"];
                if (!self.error)
                    for (CUDisplayCopy *copy in batch->copies)
                        [copy ready];
            } else {
                for (CUResource *resource in batch->resources)
                    [resource abortPrepare:batch->upload];
                [self fail:[NSString stringWithFormat:@"Vulkan submission failed (%d)", result]];
            }
        }
        for (CUResource *resource in batch->resources)
            [resource endUse:[batch->writes containsObject:resource]];
        [gpu->queueLock unlock];
        if (batch->event && !self.error)
            batch->event();
    }
    self.GPUEndTime = NSProcessInfo.processInfo.systemUptime;
    vkDestroyCommandPool(gpu->vk, _pool, NULL);
    _pool = VK_NULL_HANDLE;
    cmd = VK_NULL_HANDLE;
    [_batches removeAllObjects];
    [_retained removeAllObjects];
    _hasSlot = NO;
    dispatch_semaphore_signal(_queue->capacity);
    if (self.status == MTLCommandBufferStatusCommitted)
        [self publish:MTLCommandBufferStatusScheduled];
    [self publish:self.error ? MTLCommandBufferStatusError : MTLCommandBufferStatusCompleted];
}

- (void)submit {
    _delivery = _queue->callbacks;
    for (CUBatch *batch in _batches)
        for (CUResource *resource in batch->writes)
            if ([resource isKindOfClass:CUTexture.class]) {
                CUDisplayCopy *copy = [CUDisplayCopy reserve:(CUTexture *)resource];
                if (copy)
                    [batch->copies addObject:copy];
            }
    dispatch_async(_queue->work, ^{
      @autoreleasepool {
          [self run];
      }
    });
}
@end
