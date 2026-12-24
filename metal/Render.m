// SPDX-License-Identifier: GPL-3.0-only
// https://developer.apple.com/documentation/metal/mtlrendercommandencoder
// https://docs.vulkan.org/spec/latest/chapters/renderpass.html
#import "Render.h"
#import "Queue.h"
#import "Shader.h"
#import "Tessellation.h"
#import "Texture.h"

@implementation CUSampler
- (id<MTLDevice>)device {
    return gpu;
}
- (NSString *)label {
    return descriptor.label;
}
- (CUSampler *)clampMin:(float)low max:(float)high {
    MTLSamplerDescriptor *copy = [descriptor copy];
    copy.lodMinClamp = low;
    copy.lodMaxClamp = high;
    return (CUSampler *)[gpu newSamplerStateWithDescriptor:copy];
}
- (void)dealloc {
    if (sampler)
        vkDestroySampler(gpu->vk, sampler, NULL);
}
@end

@interface CUDepthStencil : NSObject <MTLDepthStencilState> {
  @public
    CUDevice *gpu;
    MTLDepthStencilDescriptor *descriptor;
}
@end

@implementation CUDepthStencil
- (id<MTLDevice>)device {
    return gpu;
}
- (NSString *)label {
    return descriptor.label;
}
@end

static VkSamplerAddressMode addressMode(MTLSamplerAddressMode mode) {
    switch (mode) {
    case MTLSamplerAddressModeMirrorClampToEdge:
        return VK_SAMPLER_ADDRESS_MODE_MIRROR_CLAMP_TO_EDGE;
    case MTLSamplerAddressModeRepeat:
        return VK_SAMPLER_ADDRESS_MODE_REPEAT;
    case MTLSamplerAddressModeMirrorRepeat:
        return VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT;
    case MTLSamplerAddressModeClampToBorderColor:
    case MTLSamplerAddressModeClampToZero:
        return VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_BORDER;
    default:
        return VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
    }
}

static VkStencilOpState stencilFace(MTLStencilDescriptor *face) {
    if (!face)
        return (VkStencilOpState){.compareOp = VK_COMPARE_OP_ALWAYS};
    return (VkStencilOpState){.failOp = (VkStencilOp)face.stencilFailureOperation,
                              .passOp = (VkStencilOp)face.depthStencilPassOperation,
                              .depthFailOp = (VkStencilOp)face.depthFailureOperation,
                              .compareOp = (VkCompareOp)face.stencilCompareFunction,
                              .compareMask = face.readMask,
                              .writeMask = face.writeMask};
}

static VkBlendFactor blendFactor(MTLBlendFactor factor) {
    static const VkBlendFactor factors[] = {VK_BLEND_FACTOR_ZERO,
                                            VK_BLEND_FACTOR_ONE,
                                            VK_BLEND_FACTOR_SRC_COLOR,
                                            VK_BLEND_FACTOR_ONE_MINUS_SRC_COLOR,
                                            VK_BLEND_FACTOR_SRC_ALPHA,
                                            VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
                                            VK_BLEND_FACTOR_DST_COLOR,
                                            VK_BLEND_FACTOR_ONE_MINUS_DST_COLOR,
                                            VK_BLEND_FACTOR_DST_ALPHA,
                                            VK_BLEND_FACTOR_ONE_MINUS_DST_ALPHA,
                                            VK_BLEND_FACTOR_SRC_ALPHA_SATURATE,
                                            VK_BLEND_FACTOR_CONSTANT_COLOR,
                                            VK_BLEND_FACTOR_ONE_MINUS_CONSTANT_COLOR,
                                            VK_BLEND_FACTOR_CONSTANT_ALPHA,
                                            VK_BLEND_FACTOR_ONE_MINUS_CONSTANT_ALPHA,
                                            VK_BLEND_FACTOR_SRC1_COLOR,
                                            VK_BLEND_FACTOR_ONE_MINUS_SRC1_COLOR,
                                            VK_BLEND_FACTOR_SRC1_ALPHA,
                                            VK_BLEND_FACTOR_ONE_MINUS_SRC1_ALPHA};
    return factor < sizeof factors / sizeof *factors ? factors[factor] : VK_BLEND_FACTOR_ZERO;
}

static VkPipelineColorBlendAttachmentState blendState(MTLRenderPipelineColorAttachmentDescriptor *a,
                                                      BOOL lumaAlpha) {
    MTLColorWriteMask mask = a.writeMask;
    VkColorComponentFlags channels =
        (mask & MTLColorWriteMaskRed ? VK_COLOR_COMPONENT_R_BIT : 0) |
        (mask & MTLColorWriteMaskGreen ? VK_COLOR_COMPONENT_G_BIT : 0) |
        (mask & MTLColorWriteMaskBlue ? VK_COLOR_COMPONENT_B_BIT : 0) |
        (mask & MTLColorWriteMaskAlpha ? VK_COLOR_COMPONENT_A_BIT : 0);
    // LA08 stores alpha in green. A blend preserving destination alpha must not replace it.
    if (lumaAlpha && a.blendingEnabled && a.sourceAlphaBlendFactor == MTLBlendFactorZero &&
        a.destinationAlphaBlendFactor == MTLBlendFactorOne &&
        a.alphaBlendOperation == MTLBlendOperationAdd)
        channels &= ~VK_COLOR_COMPONENT_G_BIT;
    return (VkPipelineColorBlendAttachmentState){
        .blendEnable = a.blendingEnabled,
        .srcColorBlendFactor = blendFactor(a.sourceRGBBlendFactor),
        .dstColorBlendFactor = blendFactor(a.destinationRGBBlendFactor),
        .colorBlendOp = (VkBlendOp)a.rgbBlendOperation,
        .srcAlphaBlendFactor = blendFactor(a.sourceAlphaBlendFactor),
        .dstAlphaBlendFactor = blendFactor(a.destinationAlphaBlendFactor),
        .alphaBlendOp = (VkBlendOp)a.alphaBlendOperation,
        .colorWriteMask = channels};
}

static VkFormat vertexFormat(MTLVertexFormat format) {
    static const VkFormat formats[] = {VK_FORMAT_UNDEFINED,
                                       VK_FORMAT_R8G8_UINT,
                                       VK_FORMAT_R8G8B8_UINT,
                                       VK_FORMAT_R8G8B8A8_UINT,
                                       VK_FORMAT_R8G8_SINT,
                                       VK_FORMAT_R8G8B8_SINT,
                                       VK_FORMAT_R8G8B8A8_SINT,
                                       VK_FORMAT_R8G8_UNORM,
                                       VK_FORMAT_R8G8B8_UNORM,
                                       VK_FORMAT_R8G8B8A8_UNORM,
                                       VK_FORMAT_R8G8_SNORM,
                                       VK_FORMAT_R8G8B8_SNORM,
                                       VK_FORMAT_R8G8B8A8_SNORM,
                                       VK_FORMAT_R16G16_UINT,
                                       VK_FORMAT_R16G16B16_UINT,
                                       VK_FORMAT_R16G16B16A16_UINT,
                                       VK_FORMAT_R16G16_SINT,
                                       VK_FORMAT_R16G16B16_SINT,
                                       VK_FORMAT_R16G16B16A16_SINT,
                                       VK_FORMAT_R16G16_UNORM,
                                       VK_FORMAT_R16G16B16_UNORM,
                                       VK_FORMAT_R16G16B16A16_UNORM,
                                       VK_FORMAT_R16G16_SNORM,
                                       VK_FORMAT_R16G16B16_SNORM,
                                       VK_FORMAT_R16G16B16A16_SNORM,
                                       VK_FORMAT_R16G16_SFLOAT,
                                       VK_FORMAT_R16G16B16_SFLOAT,
                                       VK_FORMAT_R16G16B16A16_SFLOAT,
                                       VK_FORMAT_R32_SFLOAT,
                                       VK_FORMAT_R32G32_SFLOAT,
                                       VK_FORMAT_R32G32B32_SFLOAT,
                                       VK_FORMAT_R32G32B32A32_SFLOAT,
                                       VK_FORMAT_R32_SINT,
                                       VK_FORMAT_R32G32_SINT,
                                       VK_FORMAT_R32G32B32_SINT,
                                       VK_FORMAT_R32G32B32A32_SINT,
                                       VK_FORMAT_R32_UINT,
                                       VK_FORMAT_R32G32_UINT,
                                       VK_FORMAT_R32G32B32_UINT,
                                       VK_FORMAT_R32G32B32A32_UINT,
                                       VK_FORMAT_A2B10G10R10_SNORM_PACK32,
                                       VK_FORMAT_A2B10G10R10_UNORM_PACK32,
                                       VK_FORMAT_B8G8R8A8_UNORM,
                                       VK_FORMAT_UNDEFINED,
                                       VK_FORMAT_UNDEFINED,
                                       VK_FORMAT_R8_UINT,
                                       VK_FORMAT_R8_SINT,
                                       VK_FORMAT_R8_UNORM,
                                       VK_FORMAT_R8_SNORM,
                                       VK_FORMAT_R16_UINT,
                                       VK_FORMAT_R16_SINT,
                                       VK_FORMAT_R16_UNORM,
                                       VK_FORMAT_R16_SNORM,
                                       VK_FORMAT_R16_SFLOAT,
                                       VK_FORMAT_B10G11R11_UFLOAT_PACK32,
                                       VK_FORMAT_E5B9G9R9_UFLOAT_PACK32};
    return format < sizeof formats / sizeof *formats ? formats[format] : VK_FORMAT_UNDEFINED;
}

typedef struct {
    VkFormat colors[8], depth, stencil;
    uint32_t colorCount, laMask, viewportCount;
    VkPrimitiveTopology primitive;
    VkCullModeFlags cull;
    VkFrontFace front;
    VkPolygonMode fill;
    VkBool32 clamp;
    VkPipelineDepthStencilStateCreateInfo tests;
} CURasterState;

@interface CURenderPipeline : CUPipelineLayout <MTLRenderPipelineState> {
  @public
    MTLRenderPipelineDescriptor *descriptor;
    CUTessellation *tess;
    NSMutableDictionary<NSData *, NSValue *> *variants;
    VkVertexInputBindingDescription streams[31];
    VkVertexInputAttributeDescription attributes[31];
    uint32_t streamCount, attributeCount;
}
- (BOOL)configure:(MTLRenderPipelineDescriptor *)source;
- (VkPipeline)pipelineFor:(const CURasterState *)state commandBuffer:(CUCommandBuffer *)cb;
@end

@implementation CURenderPipeline
- (id<MTLDevice>)device {
    return gpu;
}
- (NSString *)label {
    return descriptor.label;
}
- (BOOL)supportIndirectCommandBuffers {
    return NO;
}
- (NSUInteger)maxTotalThreadsPerThreadgroup {
    return gpu->properties.limits.maxComputeWorkGroupInvocations;
}
- (BOOL)configure:(MTLRenderPipelineDescriptor *)source {
    descriptor = [source copy];
    variants = [NSMutableDictionary new];
    if (tess)
        return YES;
    uint32_t mask = 0;
    MTLVertexDescriptor *input = descriptor.vertexDescriptor;
    for (unsigned i = 0; input && i < 31; i++) {
        MTLVertexAttributeDescriptor *attr = input.attributes[i];
        if (attr.format == MTLVertexFormatInvalid)
            continue;
        VkFormat format = vertexFormat(attr.format);
        NSUInteger slot = attr.bufferIndex;
        if (!format || slot >= 31)
            return NO;
        attributes[attributeCount++] =
            (VkVertexInputAttributeDescription){i, slot, format, attr.offset};
        if (mask & (1u << slot))
            continue;
        mask |= 1u << slot;
        MTLVertexBufferLayoutDescriptor *stream = input.layouts[slot];
        BOOL instance = stream.stepFunction == MTLVertexStepFunctionPerInstance;
        if (instance && stream.stepRate != 1)
            return NO;
        streams[streamCount++] = (VkVertexInputBindingDescription){
            slot, stream.stepFunction == MTLVertexStepFunctionConstant ? 0 : stream.stride,
            instance ? VK_VERTEX_INPUT_RATE_INSTANCE : VK_VERTEX_INPUT_RATE_VERTEX};
    }
    return YES;
}

- (VkPipeline)pipelineFor:(const CURasterState *)state commandBuffer:(CUCommandBuffer *)cb {
    NSData *key = [NSData dataWithBytes:state length:sizeof *state];
    @synchronized(self) {
        VkPipeline pipeline = [variants[key] pointerValue];
        if (pipeline)
            return pipeline;
        VkPipelineShaderStageCreateInfo stages[4];
        unsigned count = shaders[1] ? 2 : 1;
        for (unsigned i = 0; i < count; i++) {
            stages[i] = (VkPipelineShaderStageCreateInfo){
                .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
                .stage = i ? VK_SHADER_STAGE_FRAGMENT_BIT : VK_SHADER_STAGE_VERTEX_BIT,
                .module = shaders[i]->module,
                .pName = shaders[i]->entry.UTF8String};
        }
        VkPipelineTessellationStateCreateInfo patches = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_TESSELLATION_STATE_CREATE_INFO,
            .patchControlPoints = 1};
        if (tess) {
            if (shaders[1])
                stages[3] = stages[1];
            stages[0].module = tess->vertex;
            stages[0].pName = "main";
            stages[1] = stages[2] = stages[0];
            stages[1].stage = VK_SHADER_STAGE_TESSELLATION_CONTROL_BIT;
            stages[1].module = tess->control;
            stages[2].stage = VK_SHADER_STAGE_TESSELLATION_EVALUATION_BIT;
            stages[2].module = tess->evaluation;
            count += 2;
        }
        VkPipelineVertexInputStateCreateInfo input = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
            .vertexBindingDescriptionCount = streamCount,
            .pVertexBindingDescriptions = streams,
            .vertexAttributeDescriptionCount = attributeCount,
            .pVertexAttributeDescriptions = attributes};
        VkPipelineInputAssemblyStateCreateInfo assembly = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
            .topology = state->primitive,
            .primitiveRestartEnable = state->primitive == VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP ||
                                      state->primitive == VK_PRIMITIVE_TOPOLOGY_LINE_STRIP};
        VkPipelineViewportStateCreateInfo viewport = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO,
            .viewportCount = state->viewportCount,
            .scissorCount = state->viewportCount};
        VkPipelineRasterizationStateCreateInfo raster = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
            .depthClampEnable = state->clamp,
            .rasterizerDiscardEnable = !descriptor.rasterizationEnabled,
            .polygonMode = state->fill,
            .cullMode = state->cull,
            .frontFace = state->front,
            .depthBiasEnable = YES,
            .lineWidth = 1};
        VkPipelineMultisampleStateCreateInfo samples = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
            .rasterizationSamples = (VkSampleCountFlagBits)descriptor.rasterSampleCount,
            .alphaToCoverageEnable = descriptor.alphaToCoverageEnabled,
            .alphaToOneEnable = descriptor.alphaToOneEnabled};
        VkPipelineColorBlendAttachmentState attachments[8];
        for (unsigned i = 0; i < state->colorCount; i++)
            attachments[i] =
                blendState(descriptor.colorAttachments[i], (state->laMask & (1u << i)) != 0);
        VkPipelineColorBlendStateCreateInfo blend = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
            .attachmentCount = state->colorCount,
            .pAttachments = attachments};
        VkDynamicState changes[] = {VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR,
                                    VK_DYNAMIC_STATE_DEPTH_BIAS, VK_DYNAMIC_STATE_BLEND_CONSTANTS,
                                    VK_DYNAMIC_STATE_STENCIL_REFERENCE};
        VkPipelineDynamicStateCreateInfo dynamic = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO,
            .dynamicStateCount = sizeof changes / sizeof *changes,
            .pDynamicStates = changes};
        VkPipelineRenderingCreateInfo rendering = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO,
            .colorAttachmentCount = state->colorCount,
            .pColorAttachmentFormats = state->colors,
            .depthAttachmentFormat = state->depth,
            .stencilAttachmentFormat = state->stencil};
        VkGraphicsPipelineCreateInfo info = {.sType =
                                                 VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
                                             .pNext = &rendering,
                                             .stageCount = count,
                                             .pStages = stages,
                                             .pVertexInputState = &input,
                                             .pInputAssemblyState = &assembly,
                                             .pTessellationState = tess ? &patches : NULL,
                                             .pViewportState = &viewport,
                                             .pRasterizationState = &raster,
                                             .pMultisampleState = &samples,
                                             .pDepthStencilState = &state->tests,
                                             .pColorBlendState = &blend,
                                             .pDynamicState = &dynamic,
                                             .layout = layout};
        VkResult result =
            vkCreateGraphicsPipelines(gpu->vk, VK_NULL_HANDLE, 1, &info, NULL, &pipeline);
        if (result != VK_SUCCESS) {
            [cb fail:[NSString
                         stringWithFormat:@"vkCreateGraphicsPipelines failed (%d) for %@ + %@",
                                          result, descriptor.vertexFunction.name,
                                          descriptor.fragmentFunction.name]];
            return VK_NULL_HANDLE;
        }
        variants[key] = [NSValue valueWithPointer:pipeline];
        return pipeline;
    }
}
- (void)dealloc {
    for (NSValue *value in variants.allValues)
        vkDestroyPipeline(gpu->vk, value.pointerValue, NULL);
}
@end

@implementation CUDevice (Render)
- (id<MTLSamplerState>)newSamplerStateWithDescriptor:(MTLSamplerDescriptor *)d {
    CUSampler *state = [CUSampler new];
    state->gpu = self;
    state->descriptor = [d copy];
    BOOL mip = d.mipFilter != MTLSamplerMipFilterNotMipmapped;
    VkBorderColor border = VK_BORDER_COLOR_FLOAT_TRANSPARENT_BLACK;
    if (d.borderColor == MTLSamplerBorderColorOpaqueWhite)
        border = VK_BORDER_COLOR_FLOAT_OPAQUE_WHITE;
    else if (d.borderColor == MTLSamplerBorderColorOpaqueBlack)
        border = VK_BORDER_COLOR_FLOAT_OPAQUE_BLACK;
    VkSamplerCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
        .magFilter = (VkFilter)d.magFilter,
        .minFilter = (VkFilter)d.minFilter,
        .mipmapMode = d.mipFilter == MTLSamplerMipFilterLinear ? VK_SAMPLER_MIPMAP_MODE_LINEAR
                                                               : VK_SAMPLER_MIPMAP_MODE_NEAREST,
        .addressModeU = addressMode(d.sAddressMode),
        .addressModeV = addressMode(d.tAddressMode),
        .addressModeW = addressMode(d.rAddressMode),
        .anisotropyEnable = d.maxAnisotropy > 1,
        .maxAnisotropy = MIN(d.maxAnisotropy, properties.limits.maxSamplerAnisotropy),
        .compareEnable = d.compareFunction != MTLCompareFunctionNever,
        .compareOp = (VkCompareOp)d.compareFunction,
        .minLod = mip ? d.lodMinClamp : 0,
        .maxLod = mip ? d.lodMaxClamp : 0,
        .borderColor = border,
        .unnormalizedCoordinates = !d.normalizedCoordinates};
    if (vkCreateSampler(vk, &info, NULL, &state->sampler) != VK_SUCCESS)
        return nil;
    return state;
}
- (id<MTLDepthStencilState>)newDepthStencilStateWithDescriptor:
    (MTLDepthStencilDescriptor *)descriptor {
    CUDepthStencil *state = [CUDepthStencil new];
    state->gpu = self;
    state->descriptor = [descriptor copy];
    return state;
}
- (id<MTLRenderPipelineState>)
    newRenderPipelineStateWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor
                                 options:(MTLPipelineOption)options
                              reflection:(MTLAutoreleasedRenderPipelineReflection *)reflection
                                   error:(NSError **)error {
    // CoreDisplay reads the error even when pipeline creation succeeds.
    if (error)
        *error = nil;
    CUFunction *vertex = CUGetFunction(descriptor.vertexFunction, error);
    if (!vertex)
        return nil;
    CUFunction *fragment =
        descriptor.fragmentFunction ? CUGetFunction(descriptor.fragmentFunction, error) : nil;
    if (descriptor.fragmentFunction && !fragment)
        return nil;
    if (@available(macOS 12.0, *)) {
        if ([descriptor respondsToSelector:@selector(vertexLinkedFunctions)] &&
            descriptor.vertexLinkedFunctions.functions.count)
            vertex = CULinkFunction(vertex, descriptor.vertexLinkedFunctions, error);
        if (fragment && [descriptor respondsToSelector:@selector(fragmentLinkedFunctions)] &&
            descriptor.fragmentLinkedFunctions.functions.count)
            fragment = CULinkFunction(fragment, descriptor.fragmentLinkedFunctions, error);
    }
    if (!vertex || (descriptor.fragmentFunction && !fragment))
        return nil;
    CUShader *vs = [vertex shaderWithSamples:descriptor.rasterSampleCount error:error];
    if (!vs)
        return nil;
    CUShader *fs = [fragment shaderWithSamples:descriptor.rasterSampleCount error:error];
    if (fragment && !fs)
        return nil;
    CUTessellation *tess = nil;
    if (vs.evaluatesPatches) {
        tess = [[CUTessellation alloc] initWithDevice:self
                                           descriptor:descriptor
                                               shader:vs
                                                error:error];
        if (!tess)
            return nil;
    }
    CURenderPipeline *pipeline =
        [[CURenderPipeline alloc] initWithDevice:self
                                          shader:vs
                                        fragment:fs
                                      firstStage:tess ? VK_SHADER_STAGE_TESSELLATION_EVALUATION_BIT
                                                      : VK_SHADER_STAGE_VERTEX_BIT];
    if (!pipeline)
        return CUShaderError(error, @"Cannot create render pipeline layout");
    pipeline->tess = tess;
    if (![pipeline configure:descriptor])
        return CUShaderError(error, @"Invalid render pipeline layout or vertex descriptor");
    if (reflection)
        *reflection = CURenderReflection(vertex, fragment);
    return pipeline;
}
- (id<MTLRenderPipelineState>)newRenderPipelineStateWithDescriptor:
                                  (MTLRenderPipelineDescriptor *)descriptor
                                                             error:(NSError **)error {
    return [self newRenderPipelineStateWithDescriptor:descriptor
                                              options:0
                                           reflection:NULL
                                                error:error];
}
- (void)newRenderPipelineStateWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor
                           completionHandler:(MTLNewRenderPipelineStateCompletionHandler)handler {
    [self newRenderPipelineStateWithDescriptor:descriptor
                                       options:0
                             completionHandler:^(id<MTLRenderPipelineState> state,
                                                 MTLRenderPipelineReflection *reflection,
                                                 NSError *error) {
                               handler(state, error);
                             }];
}
- (void)newRenderPipelineStateWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor
                                     options:(MTLPipelineOption)options
                           completionHandler:
                               (MTLNewRenderPipelineStateWithReflectionCompletionHandler)handler {
    MTLRenderPipelineDescriptor *copy = [descriptor copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSError *error = nil;
      MTLRenderPipelineReflection *reflection = nil;
      id state = [self newRenderPipelineStateWithDescriptor:copy
                                                    options:options
                                                 reflection:&reflection
                                                      error:&error];
      handler(state, reflection, error);
    });
}
@end

@interface CUVisibility : NSObject {
  @public
    CUDevice *gpu;
    VkQueryPool query;
}
@end

@implementation CUVisibility
- (void)dealloc {
    if (query)
        vkDestroyQueryPool(gpu->vk, query, NULL);
}
@end

static BOOL integerColor(MTLPixelFormat format) {
    switch (format) {
    case MTLPixelFormatR8Uint:
    case MTLPixelFormatRG8Uint:
    case MTLPixelFormatRGBA8Uint:
    case MTLPixelFormatR8Sint:
    case MTLPixelFormatRG8Sint:
    case MTLPixelFormatRGBA8Sint:
    case MTLPixelFormatR16Uint:
    case MTLPixelFormatRG16Uint:
    case MTLPixelFormatRGBA16Uint:
    case MTLPixelFormatR16Sint:
    case MTLPixelFormatRG16Sint:
    case MTLPixelFormatRGBA16Sint:
    case MTLPixelFormatR32Uint:
    case MTLPixelFormatRG32Uint:
    case MTLPixelFormatRGBA32Uint:
    case MTLPixelFormatR32Sint:
    case MTLPixelFormatRG32Sint:
    case MTLPixelFormatRGBA32Sint:
    case MTLPixelFormatRGB10A2Uint:
        return YES;
    default:
        return NO;
    }
}

@implementation CURenderEncoder {
    CURenderPipeline *pipeline;
    CUBindings *vertex, *fragment;
    CURasterState raster;
    MTLRenderPassDescriptor *pass;
    VkRenderingAttachmentInfo colors[8], depth, stencil;
    VkExtent2D extent;
    VkRect2D scissors[16];
    CUTexture *packed, *resolved;
    CUTexture *zeroFetch;
    BOOL rendering;
    CUVisibility *visibility;
    VkDeviceSize visibilityOffset;
}

- (BOOL)attachment:(MTLRenderPassAttachmentDescriptor *)source
              info:(VkRenderingAttachmentInfo *)info
            format:(VkFormat *)format {
    info->sType = VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO;
    CUTexture *target = (CUTexture *)source.texture;
    if (!target)
        return YES;
    if (target->gpu != cb->gpu)
        return NO;
    info->imageView = [target attachmentAtLevel:source.level slice:source.slice];
    if (!info->imageView)
        return NO;
    *format = target->format;
    uint32_t width = MAX(1, target.width >> source.level);
    uint32_t height = MAX(1, target.height >> source.level);
    extent.width = extent.width ? MIN(extent.width, width) : width;
    extent.height = extent.height ? MIN(extent.height, height) : height;
    info->imageLayout = VK_IMAGE_LAYOUT_GENERAL;
    info->loadOp = source.loadAction == MTLLoadActionClear  ? VK_ATTACHMENT_LOAD_OP_CLEAR
                   : source.loadAction == MTLLoadActionLoad ? VK_ATTACHMENT_LOAD_OP_LOAD
                                                            : VK_ATTACHMENT_LOAD_OP_DONT_CARE;
    // A barrier or framebuffer fetch can split this pass. Retain the samples until the last draw.
    info->storeOp = VK_ATTACHMENT_STORE_OP_STORE;
    return YES;
}

- (void)resolve:(MTLRenderPassAttachmentDescriptor *)source info:(VkRenderingAttachmentInfo *)info {
    info->resolveMode = VK_RESOLVE_MODE_NONE;
    if (source.storeAction != MTLStoreActionStoreAndMultisampleResolve &&
        source.storeAction != MTLStoreActionMultisampleResolve)
        return;
    CUTexture *texture = (CUTexture *)source.resolveTexture;
    if (!texture || texture->gpu != cb->gpu || source.texture.sampleCount <= 1 ||
        texture.sampleCount != 1)
        return [cb fail:@"Invalid multisample resolve target"];
    info->resolveImageView = (resolved && (info == &depth || info == &stencil))
                                 ? resolved->attachment
                                 : [texture attachmentAtLevel:source.resolveLevel
                                                        slice:source.resolveSlice];
    if (!info->resolveImageView)
        return [cb fail:@"Invalid resolve subresource"];
    if (texture->surface && texture.width == extent.width && texture.height == extent.height)
        [cb overwrite:texture];
    else
        [cb track:texture write:YES];
    info->resolveImageLayout = VK_IMAGE_LAYOUT_GENERAL;
    if (info == &depth) {
        MTLMultisampleDepthResolveFilter filter = pass.depthAttachment.depthResolveFilter;
        info->resolveMode = filter == MTLMultisampleDepthResolveFilterMin ? VK_RESOLVE_MODE_MIN_BIT
                            : filter == MTLMultisampleDepthResolveFilterMax
                                ? VK_RESOLVE_MODE_MAX_BIT
                                : VK_RESOLVE_MODE_SAMPLE_ZERO_BIT;
    } else if (info == &stencil || integerColor(texture.pixelFormat))
        info->resolveMode = VK_RESOLVE_MODE_SAMPLE_ZERO_BIT;
    else
        info->resolveMode = VK_RESOLVE_MODE_AVERAGE_BIT;
}

- (instancetype)initWithCommandBuffer:(CUCommandBuffer *)commandBuffer
                           descriptor:(MTLRenderPassDescriptor *)descriptor {
    if (!(self = [super initWithCommandBuffer:commandBuffer]))
        return nil;
    vertex = [CUBindings new];
    self.factorScale = 1;
    fragment = [CUBindings new];
    pass = [descriptor copy];
    extent = (VkExtent2D){pass.renderTargetWidth, pass.renderTargetHeight};
    for (unsigned i = 0; i < 8; i++) {
        MTLRenderPassColorAttachmentDescriptor *a = pass.colorAttachments[i];
        if (![self attachment:a info:&colors[i] format:&raster.colors[i]])
            goto invalid;
        CUTexture *texture = (CUTexture *)a.texture;
        if (!texture)
            continue;
        raster.colorCount = i + 1;
        if (texture->lumaAlpha)
            raster.laMask |= 1u << i;
        MTLClearColor clear = a.clearColor;
        if (integerColor(texture.pixelFormat)) {
            double values[] = {clear.red, clear.green, clear.blue, clear.alpha};
            for (unsigned j = 0; j < 4; j++)
                colors[i].clearValue.color.uint32[j] = (uint32_t)(int64_t)values[j];
        } else {
            colors[i].clearValue.color =
                (VkClearColorValue){.float32 = {clear.red, clear.green, clear.blue, clear.alpha}};
        }
    }
    if (![self attachment:pass.depthAttachment info:&depth format:&raster.depth] ||
        ![self attachment:pass.stencilAttachment info:&stencil format:&raster.stencil] ||
        !extent.width || !extent.height)
        goto invalid;
    for (unsigned i = 0; i < 10; i++) {
        MTLRenderPassAttachmentDescriptor *a =
            i < 8    ? (MTLRenderPassAttachmentDescriptor *)pass.colorAttachments[i]
            : i == 8 ? (MTLRenderPassAttachmentDescriptor *)pass.depthAttachment
                     : pass.stencilAttachment;
        CUTexture *texture = (CUTexture *)a.texture;
        if (!texture)
            continue;
        if (texture->surface && a.loadAction != MTLLoadActionLoad &&
            texture.width == extent.width && texture.height == extent.height)
            [cb overwrite:texture];
        else
            [cb track:texture write:YES];
    }
    if (depth.imageView && stencil.imageView && depth.imageView != stencil.imageView &&
        ![self combineDepthStencil])
        goto invalid;
    depth.clearValue.depthStencil.depth = pass.depthAttachment.clearDepth;
    stencil.clearValue.depthStencil.stencil = pass.stencilAttachment.clearStencil;
    [self setScissorRect:(MTLScissorRect){0, 0, extent.width, extent.height}];
    [self setViewport:(MTLViewport){0, 0, extent.width, extent.height, 0, 1}];
    [self setDepthStencilState:nil];
    [self setDepthBias:0 slopeScale:0 clamp:0];
    [self setFrontFacingWinding:MTLWindingClockwise];
    [self setStencilReferenceValue:0];
    [self setBlendColorRed:0 green:0 blue:0 alpha:0];
    [self beginPass];
    return self;
invalid:
    [cb fail:@"Invalid render attachments"];
    return nil;
}

// Vulkan dynamic rendering requires a common image view for both tests. Metal
// can supply separate textures, including separate multisampled GL attachments.
- (BOOL)combineDepthStencil {
    CUTexture *d = (CUTexture *)pass.depthAttachment.texture;
    CUTexture *s = (CUTexture *)pass.stencilAttachment.texture;
    if (d.sampleCount != s.sampleCount || d->format != VK_FORMAT_D32_SFLOAT_S8_UINT ||
        d->format != s->format)
        return NO;
    MTLTextureDescriptor *desc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float_Stencil8
                                                           width:extent.width
                                                          height:extent.height
                                                       mipmapped:NO];
    desc.usage = MTLTextureUsageRenderTarget;
    desc.storageMode = MTLStorageModePrivate;
    if (d.sampleCount > 1) {
        if (pass.depthAttachment.resolveTexture || pass.stencilAttachment.resolveTexture) {
            resolved = (CUTexture *)[self.device newTextureWithDescriptor:desc];
            if (!resolved)
                return NO;
            [cb track:resolved write:YES];
        }
        desc.textureType = MTLTextureType2DMultisample;
        desc.sampleCount = d.sampleCount;
    }
    packed = (CUTexture *)[self.device newTextureWithDescriptor:desc];
    if (!packed)
        return NO;
    [cb track:packed write:YES];
    depth.imageView = stencil.imageView = packed->attachment;
    [self copyDepthStencil:YES];
    [self barrier];
    return YES;
}

- (void)copyDepthStencil:(BOOL)load {
    for (unsigned i = 0; i < 2; i++) {
        MTLRenderPassAttachmentDescriptor *a =
            i ? (MTLRenderPassAttachmentDescriptor *)pass.stencilAttachment : pass.depthAttachment;
        VkImageAspectFlags aspect = i ? VK_IMAGE_ASPECT_STENCIL_BIT : VK_IMAGE_ASPECT_DEPTH_BIT;
        CUTexture *t = (CUTexture *)a.texture;
        VkImageCopy region = {.srcSubresource = {aspect, 0, 0, 1},
                              .dstSubresource = {aspect, t->level + a.level, t->slice + a.slice, 1},
                              .extent = {extent.width, extent.height, 1}};
        if (load) {
            if (a.loadAction != MTLLoadActionLoad)
                continue;
            VkImageSubresourceLayers origin = region.dstSubresource;
            region.dstSubresource = region.srcSubresource;
            region.srcSubresource = origin;
            vkCmdCopyImage(cb->cmd, t->image, VK_IMAGE_LAYOUT_GENERAL, packed->image,
                           VK_IMAGE_LAYOUT_GENERAL, 1, &region);
            continue;
        }
        if (a.storeAction == MTLStoreActionStore ||
            a.storeAction == MTLStoreActionStoreAndMultisampleResolve)
            vkCmdCopyImage(cb->cmd, packed->image, VK_IMAGE_LAYOUT_GENERAL, t->image,
                           VK_IMAGE_LAYOUT_GENERAL, 1, &region);
        if (resolved && (a.storeAction == MTLStoreActionMultisampleResolve ||
                         a.storeAction == MTLStoreActionStoreAndMultisampleResolve)) {
            CUTexture *output = (CUTexture *)a.resolveTexture;
            if (!output || output->format != resolved->format)
                return [cb fail:@"Incompatible depth or stencil resolve"];
            region.dstSubresource = (VkImageSubresourceLayers){
                aspect, output->level + a.resolveLevel, output->slice + a.resolveSlice, 1};
            vkCmdCopyImage(cb->cmd, resolved->image, VK_IMAGE_LAYOUT_GENERAL, output->image,
                           VK_IMAGE_LAYOUT_GENERAL, 1, &region);
        }
    }
}

- (void)beginPass {
    if (rendering)
        return;
    for (unsigned i = 0; i < raster.colorCount; i++)
        [self resolve:pass.colorAttachments[i] info:&colors[i]];
    if (raster.depth)
        [self resolve:pass.depthAttachment info:&depth];
    if (raster.stencil)
        [self resolve:pass.stencilAttachment info:&stencil];
    VkRenderingInfo info = {.sType = VK_STRUCTURE_TYPE_RENDERING_INFO,
                            .renderArea = {{0, 0}, extent},
                            .layerCount = 1,
                            .colorAttachmentCount = raster.colorCount,
                            .pColorAttachments = colors,
                            .pDepthAttachment = raster.depth ? &depth : NULL,
                            .pStencilAttachment = raster.stencil ? &stencil : NULL};
    vkCmdBeginRendering(cb->cmd, &info);
    rendering = YES;
    for (unsigned i = 0; i < raster.colorCount; i++)
        colors[i].loadOp = VK_ATTACHMENT_LOAD_OP_LOAD;
    depth.loadOp = stencil.loadOp = VK_ATTACHMENT_LOAD_OP_LOAD;
}

- (void)barrier {
    if (rendering) {
        if (visibility)
            vkCmdEndQuery(cb->cmd, visibility->query, 0);
        vkCmdEndRendering(cb->cmd);
        rendering = NO;
        if (visibility) {
            CUBuffer *buffer = (CUBuffer *)pass.visibilityResultBuffer;
            vkCmdCopyQueryPoolResults(cb->cmd, visibility->query, 0, 1, buffer->buffer,
                                      visibilityOffset, 8,
                                      VK_QUERY_RESULT_WAIT_BIT | VK_QUERY_RESULT_64_BIT);
            visibility = nil;
        }
    }
    [super barrier];
}
- (void)endEncoding {
    [self beginPass];
    [self barrier];
    if (packed) {
        [self copyDepthStencil:NO];
        [self barrier];
    }
}
- (void)setVisibilityResultMode:(MTLVisibilityResultMode)mode offset:(NSUInteger)offset {
    [self barrier];
    if (mode == MTLVisibilityResultModeDisabled)
        return;
    CUBuffer *buffer = (CUBuffer *)pass.visibilityResultBuffer;
    if (!buffer || offset > buffer.length || buffer.length - offset < 8 || (offset & 7))
        return [cb fail:@"Invalid visibility buffer"];
    CUVisibility *item = [CUVisibility new];
    item->gpu = cb->gpu;
    VkQueryPoolCreateInfo info = {.sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO,
                                  .queryType = VK_QUERY_TYPE_OCCLUSION,
                                  .queryCount = 1};
    if (vkCreateQueryPool(cb->gpu->vk, &info, NULL, &item->query) != VK_SUCCESS)
        return [cb fail:@"Cannot allocate visibility query"];
    [cb keepAlive:item];
    [cb track:buffer write:YES];
    visibilityOffset = offset;
    visibility = item;
    vkCmdResetQueryPool(cb->cmd, item->query, 0, 1);
    [self beginPass];
    vkCmdBeginQuery(cb->cmd, item->query, 0,
                    mode == MTLVisibilityResultModeCounting ? VK_QUERY_CONTROL_PRECISE_BIT : 0);
}

- (void)setColorStoreAction:(MTLStoreAction)action atIndex:(NSUInteger)i {
    if (i >= 8)
        return [cb fail:@"Invalid colour attachment"];
    [self barrier];
    pass.colorAttachments[i].storeAction = action;
}
- (void)setDepthStoreAction:(MTLStoreAction)action {
    [self barrier];
    pass.depthAttachment.storeAction = action;
}
- (void)setStencilStoreAction:(MTLStoreAction)action {
    [self barrier];
    pass.stencilAttachment.storeAction = action;
}
- (void)setColorStoreActionOptions:(MTLStoreActionOptions)options atIndex:(NSUInteger)i {
    if (i < 8)
        pass.colorAttachments[i].storeActionOptions = options;
}
- (void)setDepthStoreActionOptions:(MTLStoreActionOptions)options {
    pass.depthAttachment.storeActionOptions = options;
}
- (void)setStencilStoreActionOptions:(MTLStoreActionOptions)options {
    pass.stencilAttachment.storeActionOptions = options;
}
- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)state {
    pipeline = (CURenderPipeline *)state;
}
- (void)setDepthStencilState:(id<MTLDepthStencilState>)state {
    MTLDepthStencilDescriptor *d = state ? ((CUDepthStencil *)state)->descriptor : nil;
    raster.tests = (VkPipelineDepthStencilStateCreateInfo){
        .sType = VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
        .depthTestEnable =
            raster.depth && d &&
            (d.depthCompareFunction != MTLCompareFunctionAlways || d.depthWriteEnabled),
        .depthWriteEnable = raster.depth && d.depthWriteEnabled,
        .depthCompareOp = (VkCompareOp)d.depthCompareFunction,
        .stencilTestEnable = raster.stencil && (d.frontFaceStencil || d.backFaceStencil),
        .front = stencilFace(d.frontFaceStencil),
        .back = stencilFace(d.backFaceStencil)};
}
- (void)setViewport:(MTLViewport)v {
    [self setViewports:&v count:1];
}
- (void)setViewports:(const MTLViewport[])values count:(NSUInteger)count {
    if (!count || count > MIN(16, cb->gpu->properties.limits.maxViewports))
        return [cb fail:@"Invalid viewport count"];
    VkViewport viewports[16];
    for (NSUInteger i = 0; i < count; i++) {
        MTLViewport v = values[i];
        viewports[i] =
            (VkViewport){v.originX, v.originY + v.height, v.width, -v.height, v.znear, v.zfar};
    }
    vkCmdSetViewport(cb->cmd, 0, count, viewports);
    if (raster.viewportCount != count)
        vkCmdSetScissor(cb->cmd, 0, count, scissors);
    raster.viewportCount = count;
}
- (void)setScissorRect:(MTLScissorRect)s {
    [self setScissorRects:&s count:1];
}
- (void)setScissorRects:(const MTLScissorRect[])values count:(NSUInteger)count {
    if (!count || count > 16)
        return [cb fail:@"Invalid scissor count"];
    for (NSUInteger i = 0; i < 16; i++) {
        MTLScissorRect s = values[i < count ? i : 0];
        uint32_t x = MIN(s.x, extent.width), y = MIN(s.y, extent.height);
        scissors[i] =
            (VkRect2D){{x, y}, {MIN(s.width, extent.width - x), MIN(s.height, extent.height - y)}};
    }
    if (raster.viewportCount)
        vkCmdSetScissor(cb->cmd, 0, raster.viewportCount, scissors);
}
- (void)setFrontFacingWinding:(MTLWinding)winding {
    raster.front =
        winding == MTLWindingClockwise ? VK_FRONT_FACE_CLOCKWISE : VK_FRONT_FACE_COUNTER_CLOCKWISE;
}
- (void)setCullMode:(MTLCullMode)mode {
    raster.cull = (VkCullModeFlags)mode;
}
- (void)setDepthClipMode:(MTLDepthClipMode)mode {
    raster.clamp = mode == MTLDepthClipModeClamp;
}
- (void)setDepthBias:(float)bias slopeScale:(float)slope clamp:(float)clamp {
    vkCmdSetDepthBias(cb->cmd, bias, clamp, slope);
}
- (void)setTriangleFillMode:(MTLTriangleFillMode)mode {
    raster.fill = mode == MTLTriangleFillModeLines ? VK_POLYGON_MODE_LINE : VK_POLYGON_MODE_FILL;
}
- (void)setBlendColorRed:(float)red green:(float)green blue:(float)blue alpha:(float)alpha {
    float color[] = {red, green, blue, alpha};
    vkCmdSetBlendConstants(cb->cmd, color);
}
- (void)setStencilReferenceValue:(uint32_t)value {
    vkCmdSetStencilReference(cb->cmd, VK_STENCIL_FACE_FRONT_AND_BACK, value);
}
- (void)setStencilFrontReferenceValue:(uint32_t)front backReferenceValue:(uint32_t)back {
    vkCmdSetStencilReference(cb->cmd, VK_STENCIL_FACE_FRONT_BIT, front);
    vkCmdSetStencilReference(cb->cmd, VK_STENCIL_FACE_BACK_BIT, back);
}
- (void)textureBarrier {
    [self barrier];
}
- (void)memoryBarrierWithScope:(MTLBarrierScope)scope
                   afterStages:(MTLRenderStages)after
                  beforeStages:(MTLRenderStages)before {
    [self barrier];
}
- (void)memoryBarrierWithResources:(const id<MTLResource>[])resources
                             count:(NSUInteger)count
                       afterStages:(MTLRenderStages)after
                      beforeStages:(MTLRenderStages)before {
    [self barrier];
}
- (void)updateFence:(id<MTLFence>)fence afterStages:(MTLRenderStages)stages {
    [self barrier];
}
- (void)waitForFence:(id<MTLFence>)fence beforeStages:(MTLRenderStages)stages {
    [self barrier];
}
- (void)useResource:(id<MTLResource>)resource
              usage:(MTLResourceUsage)usage
             stages:(MTLRenderStages)stages {
    [super useResource:resource usage:usage];
}
- (void)useResources:(const id<MTLResource>[])resources
               count:(NSUInteger)count
               usage:(MTLResourceUsage)usage
              stages:(MTLRenderStages)stages {
    [super useResources:resources count:count usage:usage];
}
- (void)useHeap:(id<MTLHeap>)heap stages:(MTLRenderStages)stages {
    [super useHeap:heap];
}
- (void)useHeaps:(const id<MTLHeap>[])heaps count:(NSUInteger)count stages:(MTLRenderStages)stages {
    [super useHeaps:heaps count:count];
}

- (void)setVertexBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)slot {
    if (slot >= 32)
        return [cb fail:@"Invalid buffer index"];
    vertex->buffers[slot] = (CUBuffer *)buffer;
    vertex->offsets[slot] = offset;
}
- (void)setVertexBufferOffset:(NSUInteger)offset atIndex:(NSUInteger)slot {
    if (slot >= 32)
        return [cb fail:@"Invalid buffer index"];
    vertex->offsets[slot] = offset;
}
- (void)setVertexBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)slot {
    if (!length)
        return [self setVertexBuffer:nil offset:0 atIndex:slot];
    id<MTLBuffer> buffer = [self.device newBufferWithBytes:bytes
                                                    length:length
                                                   options:MTLResourceStorageModeShared];
    if (!buffer)
        return [cb fail:@"Cannot allocate inline bytes"];
    [self setVertexBuffer:buffer offset:0 atIndex:slot];
}
- (void)setVertexTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)slot {
    if (slot >= 128)
        return [cb fail:@"Invalid texture index"];
    vertex->textures[slot] = (CUTexture *)texture;
}
- (void)setVertexSamplerState:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)slot {
    if (slot >= 16)
        return [cb fail:@"Invalid sampler index"];
    vertex->samplers[slot] = (CUSampler *)sampler;
}
- (void)setVertexSamplerState:(id<MTLSamplerState>)sampler
                  lodMinClamp:(float)low
                  lodMaxClamp:(float)high
                      atIndex:(NSUInteger)slot {
    [self setVertexSamplerState:[(CUSampler *)sampler clampMin:low max:high] atIndex:slot];
}
- (void)setVertexSamplerStates:(const id<MTLSamplerState>[])states
                  lodMinClamps:(const float[])low
                  lodMaxClamps:(const float[])high
                     withRange:(NSRange)range {
    for (NSUInteger i = 0; i < range.length; i++)
        [self setVertexSamplerState:states[i]
                        lodMinClamp:low[i]
                        lodMaxClamp:high[i]
                            atIndex:range.location + i];
}
- (void)setVertexSamplerStates:(const id<MTLSamplerState>[])states withRange:(NSRange)range {
    for (NSUInteger i = 0; i < range.length; i++)
        [self setVertexSamplerState:states[i] atIndex:range.location + i];
}
- (void)setVertexTextures:(const id<MTLTexture>[])textures withRange:(NSRange)range {
    for (NSUInteger i = 0; i < range.length; i++)
        [self setVertexTexture:textures[i] atIndex:range.location + i];
}
- (void)setVertexBuffers:(const id<MTLBuffer>[])buffers
                 offsets:(const NSUInteger[])offsets
               withRange:(NSRange)range {
    for (NSUInteger i = 0; i < range.length; i++)
        [self setVertexBuffer:buffers[i] offset:offsets[i] atIndex:range.location + i];
}

- (void)setFragmentBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)slot {
    if (slot >= 32)
        return [cb fail:@"Invalid buffer index"];
    fragment->buffers[slot] = (CUBuffer *)buffer;
    fragment->offsets[slot] = offset;
}
- (void)setFragmentBufferOffset:(NSUInteger)offset atIndex:(NSUInteger)slot {
    if (slot >= 32)
        return [cb fail:@"Invalid buffer index"];
    fragment->offsets[slot] = offset;
}
- (void)setFragmentBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)slot {
    if (!length)
        return [self setFragmentBuffer:nil offset:0 atIndex:slot];
    id<MTLBuffer> buffer = [self.device newBufferWithBytes:bytes
                                                    length:length
                                                   options:MTLResourceStorageModeShared];
    if (!buffer)
        return [cb fail:@"Cannot allocate inline bytes"];
    [self setFragmentBuffer:buffer offset:0 atIndex:slot];
}
- (void)setFragmentTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)slot {
    if (slot >= 128)
        return [cb fail:@"Invalid texture index"];
    fragment->textures[slot] = (CUTexture *)texture;
}
- (void)setFragmentSamplerState:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)slot {
    if (slot >= 16)
        return [cb fail:@"Invalid sampler index"];
    fragment->samplers[slot] = (CUSampler *)sampler;
}
- (void)setFragmentSamplerState:(id<MTLSamplerState>)sampler
                    lodMinClamp:(float)low
                    lodMaxClamp:(float)high
                        atIndex:(NSUInteger)slot {
    [self setFragmentSamplerState:[(CUSampler *)sampler clampMin:low max:high] atIndex:slot];
}
- (void)setFragmentSamplerStates:(const id<MTLSamplerState>[])states
                    lodMinClamps:(const float[])low
                    lodMaxClamps:(const float[])high
                       withRange:(NSRange)range {
    for (NSUInteger i = 0; i < range.length; i++)
        [self setFragmentSamplerState:states[i]
                          lodMinClamp:low[i]
                          lodMaxClamp:high[i]
                              atIndex:range.location + i];
}
- (void)setFragmentSamplerStates:(const id<MTLSamplerState>[])states withRange:(NSRange)range {
    for (NSUInteger i = 0; i < range.length; i++)
        [self setFragmentSamplerState:states[i] atIndex:range.location + i];
}
- (void)setFragmentTextures:(const id<MTLTexture>[])textures withRange:(NSRange)range {
    for (NSUInteger i = 0; i < range.length; i++)
        [self setFragmentTexture:textures[i] atIndex:range.location + i];
}
- (void)setFragmentBuffers:(const id<MTLBuffer>[])buffers
                   offsets:(const NSUInteger[])offsets
                 withRange:(NSRange)range {
    for (NSUInteger i = 0; i < range.length; i++)
        [self setFragmentBuffer:buffers[i] offset:offsets[i] atIndex:range.location + i];
}

- (BOOL)copyAttachment:(NSUInteger)slot {
    if (slot >= 8)
        return
            [self reject:[NSString stringWithFormat:@"Framebuffer input %lu out of range", slot]];
    MTLRenderPassColorAttachmentDescriptor *a = pass.colorAttachments[slot];
    CUTexture *source = (CUTexture *)a.texture;
    // Specialised Core Animation shaders can still declare absent colour inputs.
    // Fetch uses pixel coordinates, so the zero image must cover the whole pass.
    if (!source && zeroFetch) {
        fragment->fetch[slot] = zeroFetch;
        return YES;
    }
    [self barrier];
    CUTexture *copy = fragment->fetch[slot];
    if (!copy) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor
            texture2DDescriptorWithPixelFormat:source ? source.pixelFormat
                                                      : MTLPixelFormatRGBA8Unorm
                                         width:extent.width
                                        height:extent.height
                                     mipmapped:NO];
        d.storageMode = MTLStorageModePrivate;
        d.usage = MTLTextureUsageShaderRead;
        fragment->fetch[slot] = copy = (CUTexture *)[self.device newTextureWithDescriptor:d];
        if (!copy)
            return [self
                reject:[NSString stringWithFormat:
                                     @"Cannot allocate %ux%u framebuffer input %lu (format %lu)",
                                     extent.width, extent.height, slot, d.pixelFormat]];
        [cb track:copy write:YES];
    }
    if (!source) {
        zeroFetch = copy;
        VkImageSubresourceRange range = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1};
        VkClearColorValue clear = {0};
        vkCmdClearColorImage(cb->cmd, copy->image, VK_IMAGE_LAYOUT_GENERAL, &clear, 1, &range);
    } else {
        VkImageSubresourceLayers src = {VK_IMAGE_ASPECT_COLOR_BIT, source->level + a.level,
                                        source->slice + a.slice, 1};
        VkImageSubresourceLayers dst = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
        VkExtent3D size = {extent.width, extent.height, 1};
        if (source.sampleCount > 1) {
            VkImageResolve region = {.srcSubresource = src, .dstSubresource = dst, .extent = size};
            vkCmdResolveImage(cb->cmd, source->image, VK_IMAGE_LAYOUT_GENERAL, copy->image,
                              VK_IMAGE_LAYOUT_GENERAL, 1, &region);
        } else {
            VkImageCopy region = {.srcSubresource = src, .dstSubresource = dst, .extent = size};
            vkCmdCopyImage(cb->cmd, source->image, VK_IMAGE_LAYOUT_GENERAL, copy->image,
                           VK_IMAGE_LAYOUT_GENERAL, 1, &region);
        }
    }
    [self barrier];
    return YES;
}

- (CUTessellation *)tessellation {
    return pipeline ? pipeline->tess : nil;
}
- (CUBindings *)vertexBindings {
    return vertex;
}
- (VkPipelineLayout)patchLayout {
    return pipeline ? pipeline->layout : VK_NULL_HANDLE;
}
- (BOOL)preparePatchDraw {
    return [self prepareTopology:VK_PRIMITIVE_TOPOLOGY_PATCH_LIST];
}
- (BOOL)prepareDraw:(MTLPrimitiveType)primitive {
    if (primitive > MTLPrimitiveTypeTriangleStrip)
        return [self reject:[NSString stringWithFormat:@"Unsupported primitive %lu", primitive]];
    return [self prepareTopology:(VkPrimitiveTopology)primitive];
}
- (BOOL)prepareTopology:(VkPrimitiveTopology)primitive {
    if (!pipeline || pipeline->gpu != cb->gpu)
        return [self reject:pipeline ? @"Wrong render pipeline device" : @"No render pipeline set"];
    if ((pipeline->tess != nil) != (primitive == VK_PRIMITIVE_TOPOLOGY_PATCH_LIST))
        return [self reject:@"Render pipeline and patch topology disagree"];
    raster.primitive = primitive;
    VkPipeline handle = [pipeline pipelineFor:&raster commandBuffer:cb];
    if (!handle)
        return NO;
    [cb keepAlive:pipeline];
    CUShader *fs = pipeline->shaders[1];
    for (NSUInteger i = 0; fs && i < fs->bindingCount; i++) {
        CUBinding b = fs->bindings[i];
        if (b.fetch && ![self copyAttachment:b.index])
            return NO;
    }
    if (![self bind:pipeline stage:0 resources:vertex] || ![self bind:pipeline
                                                                  stage:1
                                                              resources:fragment])
        return NO;
    for (unsigned i = 0; i < pipeline->streamCount; i++) {
        uint32_t slot = pipeline->streams[i].binding;
        CUBuffer *buffer = vertex->buffers[slot];
        if (!buffer || buffer->gpu != cb->gpu)
            return
                [self reject:[NSString stringWithFormat:@"Vertex buffer %u for %@: %@", slot,
                                                        pipeline->descriptor.vertexFunction.name,
                                                        buffer ? @"wrong device" : @"not bound"]];
        if (vertex->offsets[slot] >= buffer.length)
            return [self
                reject:[NSString
                           stringWithFormat:@"Vertex buffer %u: offset %llu outside %lu bytes",
                                            slot, vertex->offsets[slot], buffer.length]];
        [cb track:buffer write:NO];
        vkCmdBindVertexBuffers(cb->cmd, slot, 1, &buffer->buffer, &vertex->offsets[slot]);
    }
    [self beginPass];
    vkCmdBindPipeline(cb->cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, handle);
    return YES;
}

- (BOOL)indices:(CUBuffer *)buffer
           type:(MTLIndexType)type
         offset:(NSUInteger)offset
          count:(NSUInteger)count {
    NSUInteger width = type == MTLIndexTypeUInt16 ? 2 : 4;
    if (!buffer || buffer->gpu != cb->gpu)
        return [self reject:buffer ? @"Wrong index buffer device" : @"Missing index buffer"];
    if (offset >= buffer.length || offset % width || count > (buffer.length - offset) / width)
        return
            [self reject:[NSString stringWithFormat:
                                       @"Index range %lu x %lu at offset %lu invalid for %lu bytes",
                                       count, width, offset, buffer.length]];
    [cb track:buffer write:NO];
    vkCmdBindIndexBuffer(cb->cmd, buffer->buffer, offset,
                         width == 2 ? VK_INDEX_TYPE_UINT16 : VK_INDEX_TYPE_UINT32);
    return YES;
}
- (void)drawPrimitives:(MTLPrimitiveType)type
           vertexStart:(NSUInteger)first
           vertexCount:(NSUInteger)count {
    [self drawPrimitives:type vertexStart:first vertexCount:count instanceCount:1];
}
- (void)drawPrimitives:(MTLPrimitiveType)type
           vertexStart:(NSUInteger)first
           vertexCount:(NSUInteger)count
         instanceCount:(NSUInteger)instances {
    [self drawPrimitives:type
             vertexStart:first
             vertexCount:count
           instanceCount:instances
            baseInstance:0];
}
- (void)drawPrimitives:(MTLPrimitiveType)type
           vertexStart:(NSUInteger)first
           vertexCount:(NSUInteger)count
         instanceCount:(NSUInteger)instances
          baseInstance:(NSUInteger)base {
    if (!count || !instances)
        return;
    if (![self prepareDraw:type])
        return;
    vkCmdDraw(cb->cmd, count, instances, first, base);
    [self finishWrites];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)type
                   indexCount:(NSUInteger)count
                    indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)buffer
            indexBufferOffset:(NSUInteger)offset {
    [self drawIndexedPrimitives:type
                     indexCount:count
                      indexType:indexType
                    indexBuffer:buffer
              indexBufferOffset:offset
                  instanceCount:1];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)type
                   indexCount:(NSUInteger)count
                    indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)buffer
            indexBufferOffset:(NSUInteger)offset
                instanceCount:(NSUInteger)instances {
    [self drawIndexedPrimitives:type
                     indexCount:count
                      indexType:indexType
                    indexBuffer:buffer
              indexBufferOffset:offset
                  instanceCount:instances
                     baseVertex:0
                   baseInstance:0];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)type
                   indexCount:(NSUInteger)count
                    indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)buffer
            indexBufferOffset:(NSUInteger)offset
                instanceCount:(NSUInteger)instances
                   baseVertex:(NSInteger)vertexBase
                 baseInstance:(NSUInteger)base {
    if (!count || !instances)
        return;
    if (![self indices:(CUBuffer *)buffer type:indexType offset:offset count:count] ||
        ![self prepareDraw:type])
        return;
    vkCmdDrawIndexed(cb->cmd, count, instances, 0, vertexBase, base);
    [self finishWrites];
}
- (void)drawPrimitives:(MTLPrimitiveType)type
          indirectBuffer:(id<MTLBuffer>)indirectBuffer
    indirectBufferOffset:(NSUInteger)offset {
    CUBuffer *buffer = (CUBuffer *)indirectBuffer;
    if (!buffer || buffer->gpu != cb->gpu || offset > buffer.length ||
        buffer.length - offset < sizeof(VkDrawIndirectCommand) || (offset & 3) ||
        ![self prepareDraw:type])
        return [cb fail:@"Invalid indirect draw"];
    [cb track:buffer write:NO];
    vkCmdDrawIndirect(cb->cmd, buffer->buffer, offset, 1, sizeof(VkDrawIndirectCommand));
    [self finishWrites];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)type
                    indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)indices
            indexBufferOffset:(NSUInteger)start
               indirectBuffer:(id<MTLBuffer>)indirectBuffer
         indirectBufferOffset:(NSUInteger)offset {
    CUBuffer *buffer = (CUBuffer *)indirectBuffer;
    if (!buffer || buffer->gpu != cb->gpu || offset > buffer.length ||
        buffer.length - offset < sizeof(VkDrawIndexedIndirectCommand) || (offset & 3) ||
        ![self indices:(CUBuffer *)indices type:indexType offset:start count:0] ||
        ![self prepareDraw:type])
        return [cb fail:@"Invalid indexed indirect draw"];
    [cb track:buffer write:NO];
    vkCmdDrawIndexedIndirect(cb->cmd, buffer->buffer, offset, 1,
                             sizeof(VkDrawIndexedIndirectCommand));
    [self finishWrites];
}
@end

// Vulkan forbids buffer copies into multisampled images. The GL readback path
// stores the four stencil samples for each pixel in consecutive bytes.
void CUUnpackStencil(CUCommandBuffer *cb, CUBuffer *buffer, NSUInteger base, NSUInteger pitch,
                     CUTexture *target) {
    if (!buffer || !target || target.sampleCount != 4 ||
        target.pixelFormat != MTLPixelFormatR8Uint || base > buffer.length ||
        pitch < 4 * target.width || pitch > UINT32_MAX || buffer.length - base < 4 * target.width ||
        target.height - 1 > (buffer.length - base - 4 * target.width) / pitch)
        return [cb fail:@"Invalid four-sample stencil transfer"];
    static id<MTLRenderPipelineState> state;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      NSString *source = @"#include <metal_stdlib>\n"
                          "using namespace metal;\n"
                          "vertex float4 fullscreen(uint i [[vertex_id]]) {\n"
                          "    return float4(i==1 ? 3 : -1, i==2 ? 3 : -1, 0, 1);\n"
                          "}\n"
                          "fragment uint unpack(float4 p [[position]], uint lane [[sample_id]],\n"
                          "                     device const uchar *bytes [[buffer(0)]], constant "
                          "uint &pitch [[buffer(1)]]) {\n"
                          "    return bytes[uint(p.y) * pitch + uint(p.x) * 4 + lane];\n"
                          "}\n";
      id<MTLLibrary> library = [cb->gpu newLibraryWithSource:source options:nil error:NULL];
      MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
      d.vertexFunction = [library newFunctionWithName:@"fullscreen"];
      d.fragmentFunction = [library newFunctionWithName:@"unpack"];
      d.rasterSampleCount = 4;
      d.colorAttachments[0].pixelFormat = MTLPixelFormatR8Uint;
      if (d.vertexFunction && d.fragmentFunction)
          state = [cb->gpu newRenderPipelineStateWithDescriptor:d error:NULL];
    });
    if (!state)
        return [cb fail:@"Cannot create stencil transfer pipeline"];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> render = [cb renderCommandEncoderWithDescriptor:pass];
    [render setRenderPipelineState:state];
    uint32_t stride = pitch;
    [render setFragmentBuffer:buffer offset:base atIndex:0];
    [render setFragmentBytes:&stride length:sizeof stride atIndex:1];
    [render drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [render endEncoding];
}
