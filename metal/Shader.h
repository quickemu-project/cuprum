// SPDX-License-Identifier: GPL-3.0-only
#import "Cuprum.h"

typedef struct {
    uint32_t set, binding, index, count, size;
    uint32_t bufferIndex, fieldOffset;
    VkDescriptorType type;
    VkSampler sampler;
    MTLTextureType textureType;
    MTLDataType component;
    BOOL writable, fetch, embedded;
} CUBinding;

@interface CUShader : NSObject {
  @public
    VkShaderModule module;
    NSString *entry;
    NSUInteger bindingCount;
    CUBinding *bindings;
}
@property NSDictionary *reflection;
@property NSData *spirv;
@property BOOL evaluatesPatches;
@property NSString *cacheKey;
@property NSArray *cacheEntry;
@end

@interface CUFunction : NSObject <MTLFunction>
@property(copy) NSString *label;
@property NSString *source, *stage;
@property NSDictionary<NSNumber *, NSData *> *constants;
@property NSData *pluginReturn;
- (CUShader *)shaderWithThreads:(MTLSize)threads error:(NSError **)error;
- (CUShader *)shaderWithThreads:(MTLSize)threads
                        lengths:(const uint32_t *)lengths
                        stageIn:(MTLStageInputOutputDescriptor *)stageIn
                          error:(NSError **)error;
- (CUShader *)shaderWithSamples:(NSUInteger)samples error:(NSError **)error;
- (NSArray *)arguments;
@end

CUFunction *CUGetFunction(id function, NSError **error);
CUFunction *CULinkFunction(CUFunction *function, MTLLinkedFunctions *linked, NSError **error)
    API_AVAILABLE(macos(11.0));
id CURenderReflection(id vertexFunction, id fragmentFunction);
id CUComputeReflection(id function);

void *CUCompilerLLVM(void);
NSString *CUCompilerGLPath(void);
NSString *CUDisassemble(NSData *bitcode);
NSString *CULink(NSString *source, NSArray<NSString *> *modules);
NSString *CULinkVisible(CUFunction *function, NSArray<CUFunction *> *functions);
id CUShaderError(NSError **error, NSString *message);
void CURegisterShaders(NSDictionary *entries);
CUShader *CUCompile(CUFunction *function, NSUInteger samples, const uint32_t *lengths,
                    MTLStageInputOutputDescriptor *stageIn, NSError **error);
