// SPDX-License-Identifier: GPL-3.0-only
// Metal library and constant ABI based on plugin/NVMTL{Device,LibraryLoad,Objects}.m:
// https://github.com/nullmoth/nvidia-macos-driver/tree/9b26f2568be635f99f492371d9d409112d43a1a7/plugin
// Copyright (c) 2026 NullMoth Systems and contributors.
#import "Shader.h"
#import "Texture.h"
#import <objc/runtime.h>
#import <CommonCrypto/CommonDigest.h>

@interface MTLFunctionConstantValues (Cuprum)
- (NSArray *)newIndexedConstantArray;
- (NSArray *)newNamedConstantArray;
@end

@interface NSObject (CuprumMetalSPI)
- (NSData *)libraryDataContents;
- (id)newExternFunctionWithName:(NSString *)name;
- (NSArray *)arguments;
- (id)returnType;
- (NSData *)bitcodeData;
- (NSData *)bitcodeDataInternal;
- (unsigned char)bitcodeType;
- (NSData *)pluginData;
@end

@interface MTLIOAccelDevice (CuprumMetalSPI)
- (id)newLibraryWithCIFilters:(id)filters
      imageFilterFunctionInfo:(const void *)info
                        error:(NSError **)error;
- (id)newLibraryWithImageFilterFunctionsSPI:(id)filters
                    imageFilterFunctionInfo:(const void *)info
                                      error:(NSError **)error;
- (id)newLibraryWithDAG:(NSString *)graph functions:(NSArray *)functions error:(NSError **)error;
@end

@interface CULibrary : NSObject <MTLLibrary>
@property id<MTLDevice> device;
@property(copy) NSString *label;
@property NSData *raw;
@property id<MTLLibrary> native;
@property NSDictionary<NSString *, NSNumber *> *types;
@property NSDictionary<NSString *, NSValue *> *ranges;
@property NSArray *dependencies;
@property BOOL coreImage;
@property NSString *installName;
- (NSString *)sourceForName:(NSString *)name;
@end

@interface CUDynamicLibrary : NSObject <MTLDynamicLibrary>
@property CULibrary *library;
@property(copy) NSString *label;
@end

@interface CUDevice (Shader)
- (id<MTLLibrary>)nativeLibrary:(CULibrary *)library;
@end

@interface CUFunction ()
@property id<MTLDevice> device;
@property NSString *name;
@property CULibrary *library;
@property CUShader *compiled;
@property id<MTLFunction> native;
@property MTLFunctionOptions options;
- (id<MTLFunction>)nativeFunction;
@end

static NSUInteger constantSize(NSUInteger type) {
    const unsigned starts[] = {MTLDataTypeFloat, MTLDataTypeHalf,  MTLDataTypeInt,
                               MTLDataTypeUInt,  MTLDataTypeShort, MTLDataTypeUShort,
                               MTLDataTypeChar,  MTLDataTypeUChar, MTLDataTypeBool,
                               MTLDataTypeLong,  MTLDataTypeULong};
    const unsigned sizes[] = {4, 2, 4, 4, 2, 2, 1, 1, 1, 8, 8};
    for (unsigned i = 0; i < sizeof(starts) / sizeof(starts[0]); i++)
        if (type - starts[i] < 4)
            return sizes[i] * (type - starts[i] + 1);
    return 0;
}

static NSDictionary *readConstants(MTLFunctionConstantValues *values, NSString *source) {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    if (!values)
        return result;
    NSArray *named = [values respondsToSelector:@selector(newNamedConstantArray)]
                         ? [values newNamedConstantArray]
                         : nil;
    NSArray *indexed = [values respondsToSelector:@selector(newIndexedConstantArray)]
                           ? [values newIndexedConstantArray]
                           : nil;
    NSMutableDictionary *names = [NSMutableDictionary dictionary];
    if (named.count) {
        NSRegularExpression *pattern = [NSRegularExpression
            regularExpressionWithPattern:@"\\.MTL_FC_INIT_[^\\n]*?!\"([^\"]+)\", i32 (\\d+), i1 "
                                 options:0
                                   error:NULL];
        for (NSTextCheckingResult *match in [pattern matchesInString:source
                                                             options:0
                                                               range:NSMakeRange(0, source.length)])
            names[[source substringWithRange:[match rangeAtIndex:1]]] =
                @([[source substringWithRange:[match rangeAtIndex:2]] integerValue]);
    }
    for (id value in [(named ?: @[]) arrayByAddingObjectsFromArray:indexed ?: @[]]) {
        Ivar type = class_getInstanceVariable([value class], "_dataType");
        Ivar bytes = class_getInstanceVariable([value class], "_data");
        Ivar index = class_getInstanceVariable([value class], "_index");
        Ivar name = class_getInstanceVariable([value class], "_name");
        if (!type || !bytes || (!name && !index))
            return nil;
        const uint8_t *base = (const uint8_t *)(__bridge void *)value;
        NSUInteger width = constantSize(*(const NSUInteger *)(base + ivar_getOffset(type)));
        const void *data = *(const void *const *)(base + ivar_getOffset(bytes));
        if (!width || !data)
            return nil;
        NSNumber *key = index ? @(*(const NSUInteger *)(base + ivar_getOffset(index)))
                              : names[object_getIvar(value, name)];
        if (key)
            result[key] = [NSData dataWithBytes:data length:width];
    }
    return result;
}

@interface CUReflectedType : NSObject
@property NSString *name;
@property NSUInteger offset, argumentIndex, arrayLength, stride, argumentIndexStride, alignment,
    dataSize;
@property MTLDataType dataType, textureDataType;
@property MTLBindingAccess access;
@property MTLTextureType textureType;
@property BOOL elementIsArgumentBuffer, isDepthTexture, hasSamplerOrPointer;
@property NSArray<CUReflectedType *> *members;
@property CUReflectedType *element;
@end

@implementation CUReflectedType
- (id)memberByName:(NSString *)name {
    for (CUReflectedType *member in _members)
        if ([member.name isEqual:name])
            return member;
    return nil;
}
- (id)structType {
    return _dataType == MTLDataTypeStruct ? self : nil;
}
- (id)pointerType {
    return _dataType == MTLDataTypePointer ? self : nil;
}
- (id)textureReferenceType {
    return _dataType == MTLDataTypeTexture ? self : nil;
}
- (id)arrayType {
    return _dataType == MTLDataTypeArray ? self : nil;
}
- (MTLDataType)elementType {
    return _element.dataType;
}
- (id)elementStructType {
    return [_element structType];
}
- (id)elementPointerType {
    return [_element pointerType];
}
- (id)elementTextureReferenceType {
    return [_element textureReferenceType];
}
- (id)elementArrayType {
    return [_element arrayType];
}
@end

@interface CUBindingInfo : NSObject
@property NSString *name;
@property NSUInteger index, arrayLength, bufferDataSize;
@property MTLBindingType type;
@property MTLBindingAccess access;
@property MTLTextureType textureType;
@property MTLDataType textureDataType, bufferDataType;
@property CUReflectedType *bufferStructType, *bufferPointerType;
@end

@implementation CUBindingInfo
- (BOOL)isActive {
    return YES;
}
- (BOOL)isUsed {
    return YES;
}
- (BOOL)isArgument {
    return YES;
}
- (BOOL)isDepthTexture {
    return NO;
}
- (NSUInteger)bufferAlignment {
    return _bufferPointerType.alignment ?: 16;
}
- (NSUInteger)threadgroupMemoryAlignment {
    return 16;
}
- (NSUInteger)threadgroupMemoryDataSize {
    return self.bufferDataSize;
}
@end

@interface CUKernelArgumentInfo : CUBindingInfo
@property MTLDataType dataType;
@property NSString *typeName;
@end

@implementation CUKernelArgumentInfo
- (BOOL)isArgument {
    return NO;
}
- (id)dataTypeDescription {
    return self;
}
@end

static NSDictionary<NSString *, NSString *> *airNodes(NSString *source) {
    NSMutableDictionary *nodes = [NSMutableDictionary dictionary];
    [source enumerateLinesUsingBlock:^(NSString *line, BOOL *stop) {
      if (![line hasPrefix:@"!"] || ![line hasSuffix:@"}"])
          return;
      NSRange start = [line rangeOfString:@" = !{"];
      if (start.location == NSNotFound)
          return;
      nodes[[line substringToIndex:start.location]] = [line
          substringWithRange:NSMakeRange(NSMaxRange(start), line.length - 1 - NSMaxRange(start))];
    }];
    return nodes;
}

static NSString *airValue(NSString *node, NSString *key) {
    if (!node)
        return nil;
    NSRange marker = [node rangeOfString:[NSString stringWithFormat:@"!\"air.%@\", ", key]];
    if (marker.location == NSNotFound)
        return nil;
    NSString *value = [node substringFromIndex:NSMaxRange(marker)];
    if ([value hasPrefix:@"!\""])
        return [[value substringFromIndex:2] componentsSeparatedByString:@"\""].firstObject;
    if ([value hasPrefix:@"i32 "])
        value = [value substringFromIndex:4];
    return [value componentsSeparatedByString:@","].firstObject;
}

static MTLDataType metalType(NSString *type) {
    if ([type hasPrefix:@"packed_"])
        type = [type substringFromIndex:7];
    if ([type hasPrefix:@"texture"] || [type hasPrefix:@"depth"])
        return MTLDataTypeTexture;
    if ([type isEqual:@"sampler"])
        return MTLDataTypeSampler;
    NSDictionary *types = @{
        @"float" : @(MTLDataTypeFloat),
        @"half" : @(MTLDataTypeHalf),
        @"int" : @(MTLDataTypeInt),
        @"uint" : @(MTLDataTypeUInt),
        @"bool" : @(MTLDataTypeBool),
        @"short" : @(MTLDataTypeShort),
        @"ushort" : @(MTLDataTypeUShort),
        @"uchar" : @(MTLDataTypeUChar),
        @"char" : @(MTLDataTypeChar),
        @"long" : @(MTLDataTypeLong),
        @"ulong" : @(MTLDataTypeULong)
    };
    for (NSString *prefix in types) {
        if (![type hasPrefix:prefix])
            continue;
        NSString *suffix = [type substringFromIndex:prefix.length];
        unsigned lanes = (unsigned)suffix.intValue;
        NSUInteger offset = (lanes >= 2 && lanes <= 4) ? lanes - 1 : 0;
        if ([suffix containsString:@"x"] && lanes >= 2 && lanes <= 4) {
            NSInteger rows = [suffix componentsSeparatedByString:@"x"].lastObject.integerValue;
            if (rows >= 2 && rows <= 4)
                offset = 4 + (lanes - 2) * 3 + rows - 2;
        }
        return (MTLDataType)([types[prefix] unsignedIntegerValue] + offset);
    }
    return MTLDataTypeNone;
}

static CUKernelArgumentInfo *kernelArgument(NSString *node) {
    NSString *type = airValue(node, @"arg_type_name");
    if (!type.length)
        return nil;
    CUKernelArgumentInfo *argument = [CUKernelArgumentInfo new];
    argument.typeName = type;
    argument.type = (MTLBindingType)18;
    argument.arrayLength = 1;
    argument.name = airValue(node, @"arg_name") ?: @"";
    argument.dataType = metalType(type);
    if ([node containsString:@"!\"air.ci_pointer\""])
        argument.dataType = MTLDataTypePointer;
    return argument;
}

static MTLBindingAccess airAccess(NSString *node) {
    if ([node containsString:@"!\"air.read_write\""])
        return MTLBindingAccessReadWrite;
    if ([node containsString:@"!\"air.write\""])
        return MTLBindingAccessWriteOnly;
    return MTLBindingAccessReadOnly;
}

static CUReflectedType *pointerType(CUReflectedType *element, NSString *node, NSUInteger size) {
    CUReflectedType *pointer = [CUReflectedType new];
    pointer.dataType = MTLDataTypePointer;
    pointer.element = element;
    pointer.elementIsArgumentBuffer = [node containsString:@"!\"air.indirect_buffer\""];
    pointer.access = airAccess(node);
    pointer.dataSize = [airValue(node, @"arg_type_size") integerValue] ?: size;
    pointer.alignment = [airValue(node, @"arg_type_align_size") integerValue] ?: 16;
    return pointer;
}

// AIR encodes each member as offset, element size, array length, type and name. A preceding
// structure reference supplies its children. A trailing reference supplies its resource ID.
// https://github.com/nullmoth/nvidia-macos-driver/blob/87e524ab36f12d17c04626d6cf7fc3bde1cc63e4/translator/translator/src/meta/types.rs
static CUReflectedType *reflectStruct(NSString *key, NSDictionary *nodes, NSMutableDictionary *seen,
                                      unsigned depth) {
    if (!key || !nodes[key] || depth > 16)
        return nil;
    if (seen[key])
        return seen[key] == NSNull.null ? nil : seen[key];
    seen[key] = NSNull.null;
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      pattern = [NSRegularExpression
          regularExpressionWithPattern:
              @"(?:!\"air.struct_type_info\", (!\\d+), )?i32 (\\d+), i32 (\\d+), i32 (\\d+), "
               "!\"([^\"]*)\", !\"([^\"]*)\"(?:, !\"air.indirect_argument\", (!\\d+|i32 \\d+))?"
                               options:0
                                 error:NULL];
    });
    CUReflectedType *structure = [CUReflectedType new];
    structure.dataType = MTLDataTypeStruct;
    NSMutableArray *members = [NSMutableArray array];
    NSString *body = nodes[key];
    for (NSTextCheckingResult *match in [pattern matchesInString:body
                                                         options:0
                                                           range:NSMakeRange(0, body.length)]) {
        NSString * (^field)(NSUInteger) = ^NSString *(NSUInteger i) {
          NSRange r = [match rangeAtIndex:i];
          return r.location == NSNotFound ? nil : [body substringWithRange:r];
        };
        NSUInteger size = field(3).integerValue, length = field(4).integerValue;
        NSString *type = field(5), *resource = field(7);
        NSString *node = resource ? nodes[resource] : nil;
        NSUInteger index = [resource hasPrefix:@"i32 "]
                               ? [resource substringFromIndex:4].integerValue
                               : [airValue(node, @"location_index") integerValue];
        if ([type hasPrefix:@"array<"] && [type hasSuffix:@">"]) {
            NSRange comma = [type rangeOfString:@"," options:NSBackwardsSearch];
            if (comma.location != NSNotFound && comma.location > 6) {
                length = [type substringFromIndex:NSMaxRange(comma)].integerValue;
                if (length)
                    size /= length;
                type = [type substringWithRange:NSMakeRange(6, comma.location - 6)];
            }
        }
        CUReflectedType *nested =
            reflectStruct(field(1) ?: airValue(node, @"struct_type_info"), nodes, seen, depth + 1);
        CUReflectedType *member = [CUReflectedType new];
        member.dataType = nested ? MTLDataTypeStruct : metalType(type);
        member.members = nested.members;
        if (member.dataType == MTLDataTypeTexture) {
            member.isDepthTexture = [type hasPrefix:@"depth"];
            member.access = airAccess(node);
            member.textureDataType = metalType([type componentsSeparatedByString:@"<"].lastObject);
            BOOL array = [type containsString:@"_array"];
            member.textureType = array ? MTLTextureType2DArray : MTLTextureType2D;
            if ([type containsString:@"1d"])
                member.textureType = array ? MTLTextureType1DArray : MTLTextureType1D;
            if ([type containsString:@"3d"])
                member.textureType = MTLTextureType3D;
            if ([type containsString:@"cube"])
                member.textureType = array ? MTLTextureTypeCubeArray : MTLTextureTypeCube;
            if ([type containsString:@"2d_ms"])
                member.textureType =
                    array ? MTLTextureType2DMultisampleArray : MTLTextureType2DMultisample;
            if ([type containsString:@"texture_buffer"])
                member.textureType = MTLTextureTypeTextureBuffer;
        } else if ([node containsString:@"!\"air.buffer\""] ||
                   [node containsString:@"!\"air.indirect_buffer\""]) {
            member = pointerType(member, node, size);
        }
        if (nested.hasSamplerOrPointer || member.dataType == MTLDataTypeSampler ||
            member.dataType == MTLDataTypePointer)
            structure.hasSamplerOrPointer = YES;
        if (length) {
            CUReflectedType *array = [CUReflectedType new];
            array.dataType = MTLDataTypeArray;
            array.element = member;
            array.arrayLength = length;
            array.stride = size;
            array.argumentIndexStride = resource ? 1 : 0;
            member = array;
        }
        member.argumentIndex = index;
        member.offset = field(2).integerValue;
        member.name = field(6);
        [members addObject:member];
    }
    structure.members = members;
    seen[key] = structure;
    return structure;
}

static NSDictionary *airParameters(NSDictionary *nodes, NSString *stage) {
    NSMutableDictionary *parameters = [NSMutableDictionary dictionary];
    NSString *roots = nodes[[@"!air." stringByAppendingString:stage]];
    for (NSString *root in [roots componentsSeparatedByString:@", "]) {
        NSArray *signature = [nodes[root] componentsSeparatedByString:@", "];
        if (signature.count < 3)
            continue;
        for (NSString *ref in [nodes[signature[2]] componentsSeparatedByString:@", "]) {
            NSString *node = nodes[ref], *slot = airValue(node, @"location_index");
            if (!slot)
                continue;
            NSString *kind = nil;
            if ([node containsString:@"!\"air.texture\""])
                kind = @"texture";
            if ([node containsString:@"!\"air.sampler\""])
                kind = @"sampler";
            if ([node containsString:@"!\"air.buffer\""] ||
                [node containsString:@"!\"air.indirect_buffer\""])
                kind = @"buffer";
            if (kind)
                parameters[[kind stringByAppendingString:slot]] = node;
        }
    }
    return parameters;
}

static void reflectBuffer(CUBindingInfo *arg, NSString *node, NSDictionary *nodes,
                          NSMutableDictionary *seen) {
    CUReflectedType *element = reflectStruct(airValue(node, @"struct_type_info"), nodes, seen, 0);
    arg.bufferStructType = element;
    if (element)
        arg.bufferDataType = MTLDataTypeStruct;
    else {
        element = [CUReflectedType new];
        element.dataType = metalType(airValue(node, @"arg_type_name"));
        // SceneKit writes a plain value only when Metal reports the type of that value.
        arg.bufferDataType = element.dataType ?: MTLDataTypePointer;
    }
    if (!arg.bufferDataSize)
        arg.bufferDataSize = [airValue(node, @"buffer_size") integerValue];
    arg.bufferPointerType = pointerType(element, node, arg.bufferDataSize);
    if (!arg.bufferDataSize)
        arg.bufferDataSize = arg.bufferPointerType.dataSize;
}

// AIR numbers fields relative to their containing structure. Metal takes the flattened ID.
// https://developer.apple.com/documentation/metal/mtlargumentencoder
static NSUInteger fieldOffset(CUReflectedType *structure, NSUInteger index, BOOL texture) {
    for (CUReflectedType *field in structure.members) {
        if (index < field.argumentIndex)
            continue;
        if (field.members) {
            NSUInteger child = fieldOffset(field, index - field.argumentIndex, texture);
            if (child < NSNotFound - field.offset)
                return field.offset + child;
        } else if (field.dataType == MTLDataTypeArray &&
                   field.element.dataType == MTLDataTypeTexture) {
            NSUInteger element = index - field.argumentIndex;
            if (texture && element < field.arrayLength && field.stride >= sizeof(uint64_t) &&
                element <= (NSNotFound - field.offset) / field.stride)
                return field.offset + element * field.stride;
        } else if (index == field.argumentIndex &&
                   (field.dataType == MTLDataTypeTexture) == texture)
            return field.offset;
    }
    return NSNotFound;
}

@interface CUArgumentEncoder : NSObject <MTLArgumentEncoder>
@property(copy) NSString *label;
@property id<MTLDevice> device;
@property CUBindingInfo *binding;
@end

@implementation CUArgumentEncoder {
    CUBuffer *buffer;
    NSUInteger base;
}
- (NSUInteger)encodedLength {
    return _binding.bufferDataSize;
}
- (NSUInteger)alignment {
    return _binding.bufferAlignment;
}
- (void)setArgumentBuffer:(id<MTLBuffer>)target offset:(NSUInteger)offset {
    buffer = [target isKindOfClass:CUBuffer.class] && target.device == _device &&
                     offset <= target.length && self.encodedLength <= target.length - offset
                 ? (CUBuffer *)target
                 : nil;
    base = offset;
}
- (void)setArgumentBuffer:(id<MTLBuffer>)target
              startOffset:(NSUInteger)offset
             arrayElement:(NSUInteger)element {
    if (element > (NSUIntegerMax - offset) / self.encodedLength)
        target = nil;
    [self setArgumentBuffer:target offset:offset + element * self.encodedLength];
}
- (void *)constantDataAtIndex:(NSUInteger)index {
    NSUInteger offset = fieldOffset(_binding.bufferStructType, index, NO);
    if (!buffer.contents || offset >= self.encodedLength)
        return NULL;
    return (uint8_t *)buffer.contents + base + offset;
}
- (void)setTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index {
    NSUInteger offset = fieldOffset(_binding.bufferStructType, index, YES);
    if (offset < self.encodedLength && sizeof(uint64_t) <= self.encodedLength - offset)
        [buffer setArgumentTexture:(CUTexture *)texture atOffset:base + offset];
}
- (void)setTextures:(const id<MTLTexture>[])textures withRange:(NSRange)range {
    for (NSUInteger i = 0; i < range.length; i++)
        [self setTexture:textures[i] atIndex:range.location + i];
}
@end

@interface CUReflection : NSObject
@property NSArray *vertexArguments, *fragmentArguments, *arguments;
@property NSData *vertexPluginReturnData, *fragmentPluginReturnData;
@end

@implementation CUReflection
- (NSArray *)vertexBindings {
    return _vertexArguments;
}
- (NSArray *)fragmentBindings {
    return _fragmentArguments;
}
- (NSArray *)bindings {
    return _arguments;
}
- (NSArray *)tileArguments {
    return @[];
}
- (NSArray *)tileBindings {
    return @[];
}
- (NSArray *)objectBindings {
    return @[];
}
- (NSArray *)meshBindings {
    return @[];
}
- (uint64_t)usageFlags {
    return 0;
}
- (NSDictionary *)performanceStatistics {
    return @{};
}
@end

id CURenderReflection(id vertexFunction, id fragmentFunction) {
    CUReflection *result = [CUReflection new];
    result.vertexArguments = [vertexFunction arguments] ?: @[];
    result.fragmentArguments = [fragmentFunction arguments] ?: @[];
    result.vertexPluginReturnData = [vertexFunction pluginReturn];
    result.fragmentPluginReturnData = [fragmentFunction pluginReturn];
    return result;
}

id CUComputeReflection(id function) {
    CUReflection *result = [CUReflection new];
    result.arguments = [function arguments] ?: @[];
    return result;
}

@implementation CUFunction {
    unsigned char hashBytes[CC_SHA256_DIGEST_LENGTH];
    NSArray *kernelArguments;
    CUKernelArgumentInfo *kernelResult;
}
- (MTLFunctionType)functionType {
    if ([_stage isEqual:@"vertex"])
        return MTLFunctionTypeVertex;
    if ([_stage isEqual:@"fragment"])
        return MTLFunctionTypeFragment;
    if ([_stage isEqual:@"kernel"])
        return MTLFunctionTypeKernel;
    return MTLFunctionTypeVisible;
}
- (id<MTLFunction>)nativeFunction {
    @synchronized(self) {
        if (!_native && _library) {
            id library = [(CUDevice *)_device nativeLibrary:_library];
            if ([_library.types[_name] integerValue] == 5 &&
                [library respondsToSelector:@selector(newExternFunctionWithName:)])
                _native = [library newExternFunctionWithName:_name];
            else
                _native = [library newFunctionWithName:_name];
        }
        return _native;
    }
}
- (const void *)bitCodeHash {
    @synchronized(self) {
        if (!hashBytes[0]) {
            NSData *data = [_source dataUsingEncoding:NSUTF8StringEncoding];
            CC_SHA256(data.bytes, (CC_LONG)data.length, hashBytes);
        }
        return hashBytes;
    }
}
- (NSArray *)importedLibraries {
    return _library.dependencies ?: @[];
}
- (MTLPatchType)patchType {
    if ([_source containsString:@"!\"air.patch\", !\"quad\""])
        return MTLPatchTypeQuad;
    if ([_source containsString:@"!\"air.patch\", !\"triangle\""])
        return MTLPatchTypeTriangle;
    return MTLPatchTypeNone;
}
- (NSInteger)patchControlPointCount {
    NSRange marker = [_source rangeOfString:@"!\"air.patch_control_point\", i32 "];
    return marker.location == NSNotFound
               ? -1
               : [[_source substringFromIndex:NSMaxRange(marker)] integerValue];
}
- (NSArray *)vertexAttributes {
    return self.nativeFunction.vertexAttributes;
}
- (NSArray *)stageInputAttributes {
    return self.nativeFunction.stageInputAttributes;
}
- (NSDictionary *)functionConstantsDictionary {
    return self.nativeFunction.functionConstantsDictionary ?: @{};
}
- (id<MTLArgumentEncoder>)newArgumentEncoderWithBufferIndex:(NSUInteger)index {
    return [self newArgumentEncoderWithBufferIndex:index reflection:NULL];
}
- (id<MTLArgumentEncoder>)newArgumentEncoderWithBufferIndex:(NSUInteger)index
                                                 reflection:(MTLAutoreleasedArgument *)reflection {
    // The native function has no driver reflection for a translated pipeline. Clients can
    // request an encoder before pipeline creation, so read the layout from the AIR signature.
    NSDictionary *nodes = airNodes(_source);
    NSString *node = airParameters(nodes, _stage)[[NSString stringWithFormat:@"buffer%lu", index]];
    if (![node containsString:@"!\"air.indirect_buffer\""])
        return [self.nativeFunction newArgumentEncoderWithBufferIndex:index reflection:reflection];
    CUBindingInfo *arg = [CUBindingInfo new];
    arg.type = MTLBindingTypeBuffer;
    arg.name = airValue(node, @"arg_name");
    arg.index = index;
    arg.arrayLength = 1;
    arg.access = airAccess(node);
    reflectBuffer(arg, node, nodes, [NSMutableDictionary dictionary]);
    if (!arg.bufferDataSize || !arg.bufferStructType.members.count ||
        arg.bufferStructType.hasSamplerOrPointer)
        return nil;
    if (reflection)
        *reflection = (MTLArgument *)arg;
    CUArgumentEncoder *encoder = [CUArgumentEncoder new];
    encoder.device = _device;
    encoder.binding = arg;
    return encoder;
}
- (void)readKernelSignature {
    @synchronized(self) {
        if (kernelArguments)
            return;
        kernelArguments = @[];
        if (![_source containsString:@"!air.ci ="] && ![_source containsString:@"!air.visible ="])
            return;
        NSDictionary *nodes = airNodes(_source);
        NSString *entry = [NSString stringWithFormat:@"@%@, ", _name];
        NSArray *signature = nil;
        for (NSString *body in nodes.allValues)
            if ([body containsString:entry]) {
                signature = [body componentsSeparatedByString:@", "];
                break;
            }
        if (signature.count < 3)
            return;
        NSString *output = nodes[signature[1]];
        if (output)
            kernelResult = kernelArgument(nodes[output] ?: output);
        NSMutableArray *arguments = [NSMutableArray array];
        for (NSString *key in [nodes[signature[2]] componentsSeparatedByString:@", "]) {
            CUKernelArgumentInfo *argument = kernelArgument(nodes[key]);
            if (argument) {
                argument.index = arguments.count;
                [arguments addObject:argument];
            }
        }
        kernelArguments = arguments;
    }
}
- (id)returnType {
    id f = self.nativeFunction;
    id result = [f respondsToSelector:_cmd] ? [f returnType] : nil;
    if (result)
        return result;
    [self readKernelSignature];
    return kernelResult;
}
- (NSArray *)arguments {
    if (self.functionType == MTLFunctionTypeVisible) {
        id f = self.nativeFunction;
        // Sequoia exposes the selectors but returns nil for PortraitFilters kernels.
        NSArray *arguments = [f respondsToSelector:_cmd] ? [f arguments] : nil;
        if (arguments)
            return arguments;
        [self readKernelSignature];
        return kernelArguments;
    }
    CUShader *shader = self.compiled;
    if (!shader)
        return @[];
    NSMutableArray *arguments = [NSMutableArray array];
    NSDictionary *nodes = airNodes(_source);
    NSDictionary *parameters = airParameters(nodes, _stage);
    // Vulkan expands embedded resources into extra descriptors. Metal reflects the enclosing
    // argument buffer once, even if no direct load from that buffer survived translation.
    NSMutableIndexSet *embedded = [NSMutableIndexSet indexSet],
                      *parents = [NSMutableIndexSet indexSet];
    for (NSDictionary *item in shader.reflection[@"bindings"]) {
        NSDictionary *source = item[@"embedded_source"], *location = item[@"descriptor"];
        if (![source isKindOfClass:NSDictionary.class] ||
            ![location isKindOfClass:NSDictionary.class])
            continue;
        [embedded addIndex:[location[@"binding"] unsignedIntValue]];
        [parents addIndex:[source[@"buffer_index"] unsignedIntValue]];
    }
    NSMutableDictionary *seen = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < shader->bindingCount || parents.count; i++) {
        CUBinding b;
        if (i < shader->bindingCount) {
            b = shader->bindings[i];
            if ([embedded containsIndex:b.binding])
                continue;
        } else {
            b = (CUBinding){.type = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                            .index = (uint32_t)parents.firstIndex,
                            .count = 1};
        }
        if (b.sampler || b.fetch)
            continue;
        CUBindingInfo *arg = [CUBindingInfo new];
        NSString *kind;
        if (b.type == VK_DESCRIPTOR_TYPE_STORAGE_BUFFER) {
            kind = @"buffer";
            [parents removeIndex:b.index];
            arg.type = MTLBindingTypeBuffer;
            arg.bufferDataSize = b.size;
            arg.bufferDataType = MTLDataTypePointer;
        } else if (b.type == VK_DESCRIPTOR_TYPE_SAMPLER) {
            kind = @"sampler";
            arg.type = MTLBindingTypeSampler;
        } else {
            kind = @"texture";
            arg.type = MTLBindingTypeTexture;
            arg.textureDataType = b.component;
            arg.textureType = b.textureType;
        }
        NSString *key = [kind stringByAppendingFormat:@"%u", b.index];
        NSString *node = parameters[key];
        arg.name = airValue(node, @"arg_name") ?: key;
        arg.index = b.index;
        arg.arrayLength = b.count;
        arg.access = b.writable ? MTLBindingAccessReadWrite : MTLBindingAccessReadOnly;
        if (node)
            arg.access = airAccess(node);
        if (arg.type == MTLBindingTypeBuffer && node)
            reflectBuffer(arg, node, nodes, seen);
        [arguments addObject:arg];
    }
    return arguments;
}
- (CUShader *)shaderWithSamples:(NSUInteger)samples error:(NSError **)error {
    CUShader *shader = CUCompile(self, samples, NULL, nil, error);
    if (shader)
        self.compiled = shader;
    return shader;
}
- (CUShader *)shaderWithThreads:(MTLSize)threads error:(NSError **)error {
    return [self shaderWithThreads:threads lengths:NULL stageIn:nil error:error];
}
- (CUShader *)shaderWithThreads:(MTLSize)threads
                        lengths:(const uint32_t *)lengths
                        stageIn:(MTLStageInputOutputDescriptor *)stageIn
                          error:(NSError **)error {
    // Workgroup dimensions use Vulkan specialisation IDs 0, 1 and 2, not a separate translation.
    CUShader *shader = CUCompile(self, 1, lengths, stageIn, error);
    if (shader)
        self.compiled = shader;
    return shader;
}
@end

CUFunction *CUGetFunction(id function, NSError **error) {
    if (!function || [function isKindOfClass:CUFunction.class])
        return function;
    NSData *air = nil, *metadata = nil;
    if ([function respondsToSelector:@selector(bitcodeDataInternal)])
        air = [function bitcodeDataInternal];
    else if ([function respondsToSelector:@selector(bitcodeData)])
        air = [function bitcodeData];
    if (![air isKindOfClass:NSData.class])
        return CUShaderError(error, @"Metal function has no bitcode");
    if ([function respondsToSelector:@selector(bitcodeType)] && [function bitcodeType] == 1) {
        NSData *plugin =
            [function respondsToSelector:@selector(pluginData)] ? [function pluginData] : nil;
        air = CUCompileGL(air, [plugin isKindOfClass:NSData.class] ? plugin : nil, &metadata);
    }
    CUFunction *converted = [CUFunction new];
    converted.source = CUDisassemble(air);
    if (!converted.source)
        return CUShaderError(error, @"Could not decode function bitcode");
    converted.device = CUGetDevice();
    converted.name = [function name] ?: @"__main";
    converted.native = function;
    converted.pluginReturn = metadata;
    MTLFunctionType type = [function functionType];
    converted.stage = type == MTLFunctionTypeVertex     ? @"vertex"
                      : type == MTLFunctionTypeFragment ? @"fragment"
                      : type == MTLFunctionTypeKernel   ? @"kernel"
                                                        : @"visible";
    return converted;
}

CUFunction *CULinkFunction(CUFunction *function, MTLLinkedFunctions *linked, NSError **error) {
    // Apple's RenderBox links its icon effects as private functions.
    NSArray *functions = linked.functions ?: @[];
    if (@available(macOS 12.0, *))
        functions = [functions arrayByAddingObjectsFromArray:linked.privateFunctions ?: @[]];
    if (!functions.count || !function)
        return function;
    NSMutableArray *modules = [NSMutableArray array];
    for (id f in functions) {
        CUFunction *other = CUGetFunction(f, error);
        if (!other)
            return nil;
        [modules addObject:other];
    }
    NSString *source = CULinkVisible(function, modules);
    if (!source)
        return CUShaderError(error, @"Could not link visible functions");
    CUFunction *result = [CUFunction new];
    result.device = function.device;
    result.library = function.library;
    result.stage = function.stage;
    result.name = function.name;
    result.constants = function.constants;
    result.source = source;
    return result;
}

static uint64_t integerAt(const uint8_t *bytes, size_t length) {
    uint64_t value = 0;
    memcpy(&value, bytes, length);
    return value;
}

static NSRange bitcodeRange(NSData *data, NSUInteger offset, NSUInteger end) {
    if (offset > end || end - offset < 20)
        return NSMakeRange(0, 0);
    const uint8_t *bytes = (const uint8_t *)data.bytes + offset;
    if (integerAt(bytes, 4) != 0x0b17c0de)
        return NSMakeRange(0, 0);
    NSUInteger start = integerAt(bytes + 8, 4), length = integerAt(bytes + 12, 4);
    if (start < 20 || !length || start + length > end - offset)
        return NSMakeRange(0, 0);
    return NSMakeRange(offset, start + length);
}

static NSString *renameGlobal(NSString *source, NSString *from, NSString *to) {
    NSString *old = [NSRegularExpression escapedPatternForString:from];
    NSString *pattern = [NSString stringWithFormat:@"@(?:\"%@\"|%@(?![\\w.$-]))", old, old];
    BOOL plain = [to rangeOfString:@"^[\\w.$-]+$" options:NSRegularExpressionSearch].length;
    NSString *global = [NSString stringWithFormat:plain ? @"@%@" : @"@\"%@\"", to];
    return [source
        stringByReplacingOccurrencesOfString:pattern
                                  withString:[NSRegularExpression escapedTemplateForString:global]
                                     options:NSRegularExpressionSearch
                                       range:NSMakeRange(0, source.length)];
}

@implementation CULibrary {
    NSCache *modules;
    NSArray *exports, *entries;
}
- (BOOL)readTable:(NSMutableDictionary *)ranges types:(NSMutableDictionary *)types {
    const uint8_t *bytes = _raw.bytes;
    NSUInteger total = _raw.length;
    if (total < 88 || memcmp(bytes, "MTLB", 4))
        return NO;
    NSUInteger table = integerAt(bytes + 24, 8), size = integerAt(bytes + 32, 8);
    NSUInteger code = integerAt(bytes + 72, 8), length = integerAt(bytes + 80, 8);
    if (table > total - 4 || size > total - table - 4 || code > total || length > total - code)
        return NO;
    NSUInteger count = integerAt(bytes + table, 4), pos = table + 4;
    NSUInteger limit = pos + size;
    for (NSUInteger i = 0; i < count; i++) {
        if (limit - pos < 4)
            return NO;
        NSUInteger record = integerAt(bytes + pos, 4);
        if (record < 4 || record > limit - pos)
            return NO;
        NSUInteger end = pos + record, offset = NSNotFound;
        NSString *name = nil;
        NSNumber *type = nil;
        pos += 4;
        while (end - pos >= 4) {
            const uint8_t *tag = bytes + pos;
            pos += 4;
            if (!memcmp(tag, "ENDT", 4))
                break;
            if (end - pos < 2)
                return NO;
            NSUInteger width = integerAt(bytes + pos, 2);
            pos += 2;
            if (width > end - pos)
                return NO;
            const uint8_t *value = bytes + pos;
            if (!memcmp(tag, "NAME", 4))
                name = [[NSString alloc] initWithBytes:value
                                                length:strnlen((const char *)value, width)
                                              encoding:NSUTF8StringEncoding];
            if (!memcmp(tag, "TYPE", 4) && width)
                type = @(value[0]);
            if (!memcmp(tag, "OFFT", 4) && width >= 24)
                offset = integerAt(value + 16, 8);
            pos += width;
        }
        if (!name.length || !type || offset >= length)
            return NO;
        NSRange range = bitcodeRange(_raw, code + offset, code + length);
        if (!range.length)
            return NO;
        ranges[name] = [NSValue valueWithRange:range];
        types[name] = type;
        pos = end;
    }
    return count != 0;
}

- (BOOL)scanModules:(NSMutableDictionary *)ranges types:(NSMutableDictionary *)types {
    // Libraries produced by the runtime linker can lack the function table.
    NSRegularExpression *definition = [NSRegularExpression
        regularExpressionWithPattern:@"^define (?!internal |private )[^@\\n]*@\"?([^\"(\\n]+)\"?\\("
                             options:NSRegularExpressionAnchorsMatchLines
                               error:NULL];
    for (NSUInteger i = 0; i + 20 <= _raw.length; i++) {
        NSRange range = bitcodeRange(_raw, i, _raw.length);
        if (!range.length)
            continue;
        i += range.length - 1;
        NSString *source = CUDisassemble([_raw subdataWithRange:range]);
        if (!source)
            continue;
        NSNumber *type = [source containsString:@"!air.vertex ="]     ? @0
                         : [source containsString:@"!air.fragment ="] ? @1
                         : [source containsString:@"!air.kernel ="]   ? @2
                                                                      : @3;
        NSValue *key = [NSValue valueWithRange:range];
        for (NSTextCheckingResult *match in
             [definition matchesInString:source options:0 range:NSMakeRange(0, source.length)]) {
            NSString *name = [source substringWithRange:[match rangeAtIndex:1]];
            ranges[name] = key;
            types[name] = type;
            [modules setObject:source forKey:key];
            if (type.intValue < 3)
                break;
        }
    }
    return ranges.count > 0;
}

- (instancetype)initWithDevice:(CUDevice *)device
                          data:(NSData *)data
                        native:(id)native
                     libraries:(NSArray *)libraries
                         error:(NSError **)error {
    self = [super init];
    if (!self)
        return nil;
    _device = device;
    _raw = data;
    _native = native;
    _dependencies = [libraries copy];
    modules = [NSCache new];
    modules.countLimit = 128;
    NSMutableDictionary *ranges = [NSMutableDictionary dictionary],
                        *types = [NSMutableDictionary dictionary];
    if (![self readTable:ranges types:types]) {
        [ranges removeAllObjects];
        [types removeAllObjects];
        if (![self scanModules:ranges types:types])
            return CUShaderError(error, @"Metal library has no valid AIR modules");
    }
    _ranges = ranges;
    _types = types;
    NSMutableArray *ordinary = [NSMutableArray array], *external = [NSMutableArray array];
    BOOL hasExports = [types.allValues containsObject:@5];
    for (NSString *name in types) {
        if ([types[name] intValue] == 5)
            [external addObject:name];
        else if ([types[name] intValue] <= 2 || !hasExports)
            [ordinary addObject:name];
    }
    entries = [ordinary copy];
    exports = [external copy];
    if (!strcmp(getprogname(), "WindowServer"))
        [self warmShaders];
    if (error)
        *error = nil;
    return self;
}

- (void)warmShaders {
    static NSArray *names;
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      NSString *list = [NSString stringWithContentsOfFile:CUResourcePath(@"warm.txt")
                                                 encoding:NSUTF8StringEncoding
                                                    error:NULL];
      names = [list componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
      queue = dispatch_queue_create(
          "org.quickemu.cuprum.shaders",
          dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    });
    for (NSString *name in names) {
        if (!_ranges[name])
            continue;
        dispatch_async(queue, ^{
          @autoreleasepool {
              CUFunction *function = (CUFunction *)[self newFunctionWithName:name];
              [function shaderWithSamples:1 error:NULL];
          }
        });
    }
}

- (NSString *)sourceForName:(NSString *)name {
    NSValue *key = _ranges[name];
    if (!key)
        return nil;
    NSString *source = [modules objectForKey:key];
    if (!source) {
        source = CUDisassemble([_raw subdataWithRange:key.rangeValue]);
        if (source)
            [modules setObject:source forKey:key];
    }
    return source;
}

- (NSArray *)functionNames {
    if (!_coreImage)
        return entries;
    NSMutableArray *ordinary = [NSMutableArray array];
    for (NSString *name in entries)
        if ([_types[name] intValue] <= 2)
            [ordinary addObject:name];
    return ordinary;
}
- (NSArray *)externFunctionNames {
    return exports;
}
- (MTLLibraryType)type {
    // Core Image stores the definitions in a type-1 container rather than a type-2 dylib.
    return _raw.length > 10 &&
                   (((const uint8_t *)_raw.bytes)[10] == 2 || (exports.count && !entries.count))
               ? MTLLibraryTypeDynamic
               : MTLLibraryTypeExecutable;
}
- (NSData *)libraryDataContents {
    return _raw;
}

- (CUFunction *)function:(NSString *)name
               constants:(MTLFunctionConstantValues *)values
                   error:(NSError **)error {
    if (!name.length)
        return CUShaderError(error, @"Missing Metal function name");
    if (!_types[name] && [name containsString:@"::"]) {
        // The Metal API accepts the qualified name, but the library stores the Itanium ABI symbol.
        NSMutableString *prefix = [NSMutableString stringWithString:@"_ZN"];
        for (NSString *part in [name componentsSeparatedByString:@"::"])
            [prefix appendFormat:@"%zu%@", strlen(part.UTF8String), part];
        [prefix appendString:@"E"];
        for (NSString *symbol in entries)
            if ([symbol hasPrefix:prefix]) {
                name = symbol;
                break;
            }
    }
    NSNumber *type = _types[name];
    if (!type || ((_coreImage || exports.count) && type.intValue > 2 && type.intValue != 5))
        return CUShaderError(error, [NSString stringWithFormat:@"No such function: %@", name]);
    NSString *source = [self sourceForName:name];
    if (!source)
        return CUShaderError(error, [NSString stringWithFormat:@"Cannot read AIR for %@", name]);
    if (_dependencies.count) {
        NSMutableArray *definitions = [NSMutableArray array];
        NSMutableSet *seen = [NSMutableSet set];
        for (CUDynamicLibrary *dependency in _dependencies) {
            if (![dependency isKindOfClass:CUDynamicLibrary.class])
                continue;
            CULibrary *lib = dependency.library;
            for (NSString *symbol in lib.ranges) {
                if (![source containsString:[NSString stringWithFormat:@"@%@(", symbol]] &&
                    ![source containsString:[NSString stringWithFormat:@"@\"%@\"(", symbol]])
                    continue;
                NSString *body = [lib sourceForName:symbol];
                if (body && ![seen containsObject:body]) {
                    [definitions addObject:body];
                    [seen addObject:body];
                }
            }
        }
        source = CULink(source, definitions);
        if (!source)
            return CUShaderError(error, @"Cannot resolve external functions");
    }
    CUFunction *function = [CUFunction new];
    function.device = _device;
    function.name = name;
    function.library = self;
    function.source = source;
    function.stage = type.unsignedIntegerValue <= 2
                         ? @[ @"vertex", @"fragment", @"kernel" ][type.unsignedIntegerValue]
                         : @"visible";
    function.constants = readConstants(values, source);
    if (!function.constants)
        return CUShaderError(error, @"Unsupported Metal function constant");
    if (error)
        *error = nil;
    return function;
}

- (id)newExternFunctionWithName:(NSString *)name {
    if (![_types[name] isEqual:@5])
        return nil;
    CUFunction *fn = [self function:name constants:nil error:NULL];
    return fn.nativeFunction ?: fn;
}

- (id<MTLFunction>)newFunctionWithName:(NSString *)name {
    if (!name || [_types[name] isEqual:@5])
        return nil;
    return [self function:name constants:nil error:NULL];
}

- (id<MTLFunction>)newFunctionWithName:(NSString *)name
                        constantValues:(MTLFunctionConstantValues *)values
                                 error:(NSError **)error {
    if (!name || [_types[name] isEqual:@5])
        return CUShaderError(error, [NSString stringWithFormat:@"Unknown entry: %@", name]);
    return [self function:name constants:values error:error];
}

// VectorKit sends this private variant. The pipeline library is only a cache of compiled shaders.
- (id<MTLFunction>)newFunctionWithName:(NSString *)name
                        constantValues:(MTLFunctionConstantValues *)values
                       pipelineLibrary:(id)library
                                 error:(NSError **)error {
    return [self newFunctionWithName:name constantValues:values error:error];
}

- (void)newFunctionWithName:(NSString *)name
             constantValues:(MTLFunctionConstantValues *)values
          completionHandler:(void (^)(id<MTLFunction>, NSError *))handler {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSError *error = nil;
      id fn = [self newFunctionWithName:name constantValues:values error:&error];
      handler(fn, error);
    });
}

- (id<MTLFunction>)newFunctionWithDescriptor:(MTLFunctionDescriptor *)descriptor
                                       error:(NSError **)error {
    CUFunction *fn = (CUFunction *)[self newFunctionWithName:descriptor.name
                                              constantValues:descriptor.constantValues
                                                       error:error];
    NSString *name = descriptor.specializedName;
    if (name) {
        // A linked function is found by the name that its code defines.
        if (fn.functionType == MTLFunctionTypeVisible)
            fn.source = renameGlobal(fn.source, fn.name, name);
        fn.name = name;
    }
    fn.options = descriptor.options;
    return fn;
}

- (void)newFunctionWithDescriptor:(MTLFunctionDescriptor *)descriptor
                completionHandler:(void (^)(id<MTLFunction>, NSError *))handler {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSError *error = nil;
      id fn = [self newFunctionWithDescriptor:descriptor error:&error];
      handler(fn, error);
    });
}
@end

@implementation CUDynamicLibrary
- (id<MTLDevice>)device {
    return _library.device;
}
- (NSString *)installName {
    return _library.installName ?: @"";
}
- (BOOL)serializeToURL:(NSURL *)url error:(NSError **)error {
    return [_library.raw writeToURL:url options:NSDataWritingAtomic error:error];
}
@end

@interface CUArchive : NSObject <MTLBinaryArchive>
@property id<MTLDevice> device;
@property(copy) NSString *label;
@property NSMutableDictionary *entries;
@end

@implementation CUArchive
- (BOOL)add:(id)function samples:(NSUInteger)samples error:(NSError **)error {
    CUFunction *fn = CUGetFunction(function, error);
    CUShader *shader = [fn shaderWithSamples:samples error:error];
    if (!shader)
        return NO;
    @synchronized(self) {
        _entries[shader.cacheKey] = shader.cacheEntry;
    }
    return YES;
}
- (BOOL)addComputePipelineFunctionsWithDescriptor:(MTLComputePipelineDescriptor *)descriptor
                                            error:(NSError **)error {
    return [self add:descriptor.computeFunction samples:1 error:error];
}
- (BOOL)addRenderPipelineFunctionsWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor
                                           error:(NSError **)error {
    return [self add:descriptor.vertexFunction samples:descriptor.rasterSampleCount error:error] &&
           (!descriptor.fragmentFunction || [self add:descriptor.fragmentFunction
                                                samples:descriptor.rasterSampleCount
                                                  error:error]);
}
- (BOOL)addTileRenderPipelineFunctionsWithDescriptor:(MTLTileRenderPipelineDescriptor *)descriptor
                                               error:(NSError **)error {
    return [self add:descriptor.tileFunction samples:descriptor.rasterSampleCount error:error];
}
- (BOOL)addFunctionWithDescriptor:(MTLFunctionDescriptor *)descriptor
                          library:(id<MTLLibrary>)library
                            error:(NSError **)error {
    return [self add:[library newFunctionWithDescriptor:descriptor error:error]
             samples:1
               error:error];
}
- (BOOL)serializeToURL:(NSURL *)url error:(NSError **)error {
    @synchronized(self) {
        NSData *data =
            [NSPropertyListSerialization dataWithPropertyList:@{@"CuprumShaderArchive" : _entries}
                                                       format:NSPropertyListBinaryFormat_v1_0
                                                      options:0
                                                        error:error];
        return [data writeToURL:url options:NSDataWritingAtomic error:error];
    }
}
@end

@implementation CUDevice (Shader)
- (id<MTLLibrary>)nativeLibrary:(CULibrary *)library {
    @synchronized(library) {
        if (!library.native) {
            NSData *raw = library.raw;
            dispatch_data_t data = dispatch_data_create(
                raw.bytes, raw.length, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
                  (void)raw;
                });
            id result = [super newLibraryWithData:data error:NULL];
            if (![result isKindOfClass:CULibrary.class])
                library.native = result;
        }
        return library.native;
    }
}

- (NSArray *)nativeFunctions:(NSArray *)functions {
    NSMutableArray *result = [NSMutableArray array];
    for (id fn in functions) {
        id native = [fn isKindOfClass:CUFunction.class] ? [fn nativeFunction] : fn;
        if (!native)
            return nil;
        [result addObject:native];
    }
    return result;
}

- (id<MTLLibrary>)importLibrary:(id)native
                   dependencies:(NSArray *)dependencies
                          error:(NSError **)error {
    if (!native)
        return nil;
    if ([native isKindOfClass:CULibrary.class]) {
        if (dependencies.count)
            ((CULibrary *)native).dependencies = dependencies;
        if (error)
            *error = nil;
        return native;
    }
    NSData *data = [native respondsToSelector:@selector(libraryDataContents)]
                       ? [native libraryDataContents]
                       : nil;
    if (![data isKindOfClass:NSData.class])
        return CUShaderError(error, @"No compiled Metal library data");
    return [[CULibrary alloc] initWithDevice:self
                                        data:data
                                      native:native
                                   libraries:dependencies
                                       error:error];
}

- (id<MTLLibrary>)newLibraryWithData:(dispatch_data_t)data error:(NSError **)error {
    if (!data)
        return CUShaderError(error, @"Missing Metal library data");
    const void *bytes = NULL;
    size_t length = 0;
    __attribute__((objc_precise_lifetime)) dispatch_data_t mapped =
        dispatch_data_create_map(data, &bytes, &length);
    if (!mapped)
        return CUShaderError(error, @"Cannot map Metal library");
    return [[CULibrary alloc] initWithDevice:self
                                        data:[NSData dataWithBytes:bytes length:length]
                                      native:nil
                                   libraries:nil
                                       error:error];
}

- (id<MTLLibrary>)newLibraryWithURL:(NSURL *)url error:(NSError **)error {
    if (!url)
        return CUShaderError(error, @"Missing Metal library URL");
    if (!url.scheme)
        url = [NSURL fileURLWithPath:url.path];
    NSData *data = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:error];
    if (!data)
        return nil;
    CULibrary *library = [[CULibrary alloc] initWithDevice:self
                                                      data:data
                                                    native:nil
                                                 libraries:nil
                                                     error:error];
    library.coreImage = [url.path containsString:@"/CoreImage.framework/"];
    return library;
}
- (id<MTLLibrary>)newLibraryWithFile:(NSString *)path error:(NSError **)error {
    return [self newLibraryWithURL:path ? [NSURL fileURLWithPath:path] : nil error:error];
}
- (id<MTLLibrary>)newDefaultLibraryWithBundle:(NSBundle *)bundle error:(NSError **)error {
    return [self newLibraryWithURL:[bundle URLForResource:@"default" withExtension:@"metallib"]
                             error:error];
}
- (id<MTLLibrary>)newDefaultLibrary {
    return [self newDefaultLibraryWithBundle:NSBundle.mainBundle error:NULL];
}

- (id<MTLLibrary>)newLibraryWithSource:(NSString *)source
                               options:(MTLCompileOptions *)options
                                 error:(NSError **)error {
    NSArray *libraries = nil;
    if (@available(macOS 11, *))
        libraries = options.libraries;
    id native = [super newLibraryWithSource:source options:options error:error];
    CULibrary *lib = (CULibrary *)[self importLibrary:native dependencies:libraries error:error];
    if (@available(macOS 11, *))
        lib.installName = options.installName;
    return lib;
}
- (void)newLibraryWithSource:(NSString *)source
                     options:(MTLCompileOptions *)options
           completionHandler:(MTLNewLibraryCompletionHandler)handler {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSError *error = nil;
      id library = [self newLibraryWithSource:source options:options error:&error];
      handler(library, error);
    });
}

- (id<MTLLibrary>)newLibraryWithStitchedDescriptor:(MTLStitchedLibraryDescriptor *)descriptor
                                             error:(NSError **)error {
    MTLStitchedLibraryDescriptor *copy = [descriptor copy];
    NSArray *functions = [self nativeFunctions:descriptor.functions];
    if (!functions)
        return CUShaderError(error, @"Missing Metal stitching function");
    copy.functions = functions;
    return [self importLibrary:[super newLibraryWithStitchedDescriptor:copy error:error]
                  dependencies:nil
                         error:error];
}
- (void)newLibraryWithStitchedDescriptor:(MTLStitchedLibraryDescriptor *)descriptor
                       completionHandler:(MTLNewLibraryCompletionHandler)handler {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSError *error = nil;
      id library = [self newLibraryWithStitchedDescriptor:descriptor error:&error];
      handler(library, error);
    });
}
- (id)newLibraryWithDAG:(NSString *)graph functions:(NSArray *)functions error:(NSError **)error {
    NSArray *native = [self nativeFunctions:functions];
    if (!native)
        return CUShaderError(error, @"Missing function graph input");
    return [self importLibrary:[super newLibraryWithDAG:graph functions:native error:error]
                  dependencies:nil
                         error:error];
}
- (id)newLibraryWithCIFilters:(id)filters
      imageFilterFunctionInfo:(const void *)info
                        error:(NSError **)error {
    if ([filters isKindOfClass:NSArray.class])
        filters = [self nativeFunctions:filters] ?: filters;
    id native = [super newLibraryWithCIFilters:filters imageFilterFunctionInfo:info error:error];
    return [self importLibrary:native dependencies:nil error:error];
}
- (id)newLibraryWithImageFilterFunctionsSPI:(id)filters
                    imageFilterFunctionInfo:(const void *)info
                                      error:(NSError **)error {
    if ([filters isKindOfClass:NSArray.class])
        filters = [self nativeFunctions:filters] ?: filters;
    id native = [super newLibraryWithImageFilterFunctionsSPI:filters
                                     imageFilterFunctionInfo:info
                                                       error:error];
    return [self importLibrary:native dependencies:nil error:error];
}

- (id<MTLDynamicLibrary>)newDynamicLibrary:(id<MTLLibrary>)library error:(NSError **)error {
    if (![library isKindOfClass:CULibrary.class] || library.type != MTLLibraryTypeDynamic)
        return CUShaderError(error, @"Expected a dynamic Metal library");
    CUDynamicLibrary *result = [CUDynamicLibrary new];
    result.library = (CULibrary *)library;
    if (error)
        *error = nil;
    return result;
}
- (id<MTLDynamicLibrary>)newDynamicLibraryWithURL:(NSURL *)url error:(NSError **)error {
    id lib = [self newLibraryWithURL:url error:error];
    return lib ? [self newDynamicLibrary:lib error:error] : nil;
}
- (id<MTLBinaryArchive>)newBinaryArchiveWithDescriptor:(MTLBinaryArchiveDescriptor *)descriptor
                                                 error:(NSError **)error {
    CUArchive *archive = [CUArchive new];
    archive.device = self;
    archive.entries = [NSMutableDictionary dictionary];
    if (descriptor.url) {
        NSData *data = [NSData dataWithContentsOfURL:descriptor.url options:0 error:error];
        if (!data)
            return nil;
        id file = [NSPropertyListSerialization propertyListWithData:data
                                                            options:0
                                                             format:NULL
                                                              error:error];
        NSDictionary *entries =
            [file isKindOfClass:NSDictionary.class] ? file[@"CuprumShaderArchive"] : nil;
        if (![entries isKindOfClass:NSDictionary.class])
            return CUShaderError(error, @"Invalid Cuprum shader archive");
        archive.entries = entries.mutableCopy;
        CURegisterShaders(entries);
    }
    if (error)
        *error = nil;
    return archive;
}
@end
