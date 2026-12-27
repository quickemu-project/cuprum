// SPDX-License-Identifier: GPL-3.0-only
// AIR decoder and translator ABI:
// https://github.com/nullmoth/nvidia-macos-driver/blob/9b26f2568be635f99f492371d9d409112d43a1a7/plugin/NVMTLLibraryLoad.m
// Copyright (c) 2026 NullMoth Systems and contributors.
#import "Shader.h"
#import "nvmtl_fetch_copy.h"
#import <CommonCrypto/CommonDigest.h>
#import <ctype.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <os/log.h>
#import <sys/stat.h>

id CUShaderError(NSError **error, NSString *message) {
    message = message ?: @"Shader translation failed";
    os_log_error(OS_LOG_DEFAULT, "CuprumMetal: %{public}@", message);
    if (error)
        *error = [NSError errorWithDomain:MTLLibraryErrorDomain
                                     code:MTLLibraryErrorCompileFailure
                                 userInfo:@{NSLocalizedDescriptionKey : message}];
    return nil;
}

static NSString *compilerVersion(void) {
    static NSString *version;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      NSString *target = [[NSFileManager defaultManager]
          destinationOfSymbolicLinkAtPath:
              @"/System/Library/PrivateFrameworks/GPUCompiler.framework/Versions/Current"
                                    error:NULL];
      version = target.lastPathComponent ?: @"32023";
      if (!version.length ||
          [version rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]]
                  .location != NSNotFound)
          version = nil;
    });
    return version;
}

NSString *CUCompilerGLPath(void) {
    if (!compilerVersion())
        return nil;
    return [NSString stringWithFormat:@"/System/Library/Extensions/AppleMetalOpenGLRenderer.bundle/"
                                      @"Contents/PlugIns/libGLDPlugin%@.dylib",
                                      compilerVersion()];
}

void *CUCompilerLLVM(void) {
    static void *library;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      if (!compilerVersion())
          return;
      NSString *path =
          [NSString stringWithFormat:@"/System/Library/PrivateFrameworks/GPUCompiler.framework/"
                                     @"Versions/%@/Libraries/libLLVM.dylib",
                                     compilerVersion()];
      library = dlopen(path.fileSystemRepresentation, RTLD_LOCAL | RTLD_NOW);
    });
    return library;
}

static void diagnostic(void *info, void *context) {
    // Keep a malformed bitcode module from invoking LLVM's default fatal handler.
}

// https://llvm.org/docs/OpaquePointers.html
// Walk backwards over a complete type, including the result type of a function pointer.
static char *pointeeStart(char *line, char *end, char **address) {
    char *p = end;
    while (p > line) {
        char last = *--p;
        if (last == ' ')
            continue;
        if (last == '"') {
            while (p > line && p[-1] != '"')
                --p;
            return p - line >= 2 && p[-2] == '%' ? p - 2 : NULL;
        }
        char open = last == ')'   ? '('
                    : last == ']' ? '['
                    : last == '>' ? '<'
                    : last == '}' ? '{'
                                  : 0;
        if (!open) {
            while (p > line && (isalnum((unsigned char)p[-1]) || strchr("%._$-", p[-1])))
                --p;
            return p;
        }
        int outer = p + 1 == end;
        unsigned depth = 1;
        int quoted = 0;
        while (p > line && depth) {
            --p;
            if (*p == '"')
                quoted = !quoted;
            if (!quoted)
                depth += (*p == last) - (*p == open);
        }
        if (depth)
            return NULL;
        if (open != '(')
            return p;
        if (p - line >= 10 && !memcmp(p - 10, " addrspace", 10)) {
            p -= 10;
            if (outer)
                *address = p;
        }
    }
    return NULL;
}

static void opaquePointers(char *text) {
    char *out = text, *line = text, *lastPointerEnd = NULL;
    int quoted = 0, comment = 0;
    for (char *in = text; *in; in++) {
        if (*in == '\n') {
            line = out + 1;
            comment = quoted = 0;
        } else if (*in == '"' && !comment)
            quoted = !quoted;
        else if (*in == ';' && !quoted)
            comment = 1;
        else if (*in == '*' && !comment && !quoted) {
            char *address = NULL;
            char *start = pointeeStart(line, out, &address);
            if (out == lastPointerEnd)
                address = NULL;
            if (start && (address ?: out) - start >= 2) {
                size_t length = address ? out - address : 0;
                if (length)
                    memmove(start + 3, address, length);
                memcpy(start, "ptr", 3);
                out = start + 3 + length;
                lastPointerEnd = out;
                continue;
            }
        }
        *out++ = *in;
    }
    *out = 0;
}

// Intel's fragment compiler can select the wrong half of a register on alternating pixels.
// Widen the bits, not the floating-point value, to preserve NaNs and signed zero.
// https://github.com/llvm/llvm-project/blob/llvmorg-15.0.7/llvm/include/llvm-c/Core.h
static void widenFacingSelects(void *library, void *context, void *module) {
    typedef void *Ref;
    enum { Half = 1, Integer = 8, Vector = 13, Xor = 25, Select = 46 };
#define LLVM_API(result, name, ...)                                                                \
    result (*name)(__VA_ARGS__) = dlsym(library, "LLVM" #name);                                    \
    if (!name)                                                                                     \
    return
    LLVM_API(Ref, GetFirstFunction, Ref);
    LLVM_API(Ref, GetNextFunction, Ref);
    LLVM_API(Ref, GetFirstBasicBlock, Ref);
    LLVM_API(Ref, GetNextBasicBlock, Ref);
    LLVM_API(Ref, GetFirstInstruction, Ref);
    LLVM_API(Ref, GetNextInstruction, Ref);
    LLVM_API(unsigned, GetInstructionOpcode, Ref);
    LLVM_API(Ref, GetOperand, Ref, unsigned);
    LLVM_API(Ref, IsAArgument, Ref);
    LLVM_API(Ref, IsAInstruction, Ref);
    LLVM_API(Ref, IsAConstantInt, Ref);
    LLVM_API(Ref, TypeOf, Ref);
    LLVM_API(unsigned, GetTypeKind, Ref);
    LLVM_API(Ref, GetElementType, Ref);
    LLVM_API(unsigned, GetIntTypeWidth, Ref);
    LLVM_API(unsigned, GetVectorSize, Ref);
    LLVM_API(Ref, VectorType, Ref, unsigned);
    LLVM_API(Ref, Int16TypeInContext, Ref);
    LLVM_API(Ref, Int32TypeInContext, Ref);
    LLVM_API(Ref, CreateBuilderInContext, Ref);
    LLVM_API(void, PositionBuilderBefore, Ref, Ref);
    LLVM_API(Ref, BuildBitCast, Ref, Ref, Ref, const char *);
    LLVM_API(Ref, BuildZExt, Ref, Ref, Ref, const char *);
    LLVM_API(Ref, BuildSelect, Ref, Ref, Ref, Ref, const char *);
    LLVM_API(Ref, BuildTrunc, Ref, Ref, Ref, const char *);
    LLVM_API(void, ReplaceAllUsesWith, Ref, Ref);
    LLVM_API(void, InstructionEraseFromParent, Ref);
    LLVM_API(void, DisposeBuilder, Ref);
#undef LLVM_API
    Ref builder = CreateBuilderInContext(context);
    for (Ref fn = GetFirstFunction(module); fn; fn = GetNextFunction(fn)) {
        for (Ref block = GetFirstBasicBlock(fn); block; block = GetNextBasicBlock(block)) {
            Ref next;
            for (Ref inst = GetFirstInstruction(block); inst; inst = next) {
                next = GetNextInstruction(inst);
                if (GetInstructionOpcode(inst) != Select)
                    continue;
                Ref test = GetOperand(inst, 0), condition = test;
                if (IsAInstruction(test) && GetInstructionOpcode(test) == Xor) {
                    Ref left = GetOperand(test, 0), right = GetOperand(test, 1);
                    if (IsAConstantInt(right))
                        condition = left;
                    else if (IsAConstantInt(left))
                        condition = right;
                }
                if (!IsAArgument(condition) || GetTypeKind(TypeOf(condition)) != Integer)
                    continue;
                Ref type = TypeOf(inst);
                int vector = GetTypeKind(type) == Vector;
                Ref scalar = vector ? GetElementType(type) : type;
                if (GetTypeKind(scalar) != Half &&
                    (GetTypeKind(scalar) != Integer || GetIntTypeWidth(scalar) != 16))
                    continue;
                Ref narrow = Int16TypeInContext(context), wide = Int32TypeInContext(context);
                if (vector) {
                    narrow = VectorType(narrow, GetVectorSize(type));
                    wide = VectorType(wide, GetVectorSize(type));
                }
                PositionBuilderBefore(builder, inst);
                Ref operands[2];
                for (unsigned i = 0; i < 2; i++) {
                    Ref bits = BuildBitCast(builder, GetOperand(inst, i + 1), narrow, "");
                    operands[i] = BuildZExt(builder, bits, wide, "");
                }
                Ref selected = BuildSelect(builder, test, operands[0], operands[1], "");
                Ref bits = BuildTrunc(builder, selected, narrow, "");
                ReplaceAllUsesWith(inst, BuildBitCast(builder, bits, type, ""));
                InstructionEraseFromParent(inst);
            }
        }
    }
    DisposeBuilder(builder);
}

NSString *CUDisassemble(NSData *bitcode) {
    if (!bitcode.length || !CUCompilerLLVM())
        return nil;
    void *(*create)(void) = dlsym(CUCompilerLLVM(), "LLVMContextCreate");
    void (*dispose)(void *) = dlsym(CUCompilerLLVM(), "LLVMContextDispose");
    void (*handler)(void *, void (*)(void *, void *), void *) =
        dlsym(CUCompilerLLVM(), "LLVMContextSetDiagnosticHandler");
    void (*opaque)(void *, int) = dlsym(CUCompilerLLVM(), "LLVMContextSetOpaquePointers");
    void *(*buffer)(const char *, size_t, const char *) =
        dlsym(CUCompilerLLVM(), "LLVMCreateMemoryBufferWithMemoryRangeCopy");
    void (*release)(void *) = dlsym(CUCompilerLLVM(), "LLVMDisposeMemoryBuffer");
    int (*parse)(void *, void *, void **) = dlsym(CUCompilerLLVM(), "LLVMParseBitcodeInContext2");
    char *(*print)(void *) = dlsym(CUCompilerLLVM(), "LLVMPrintModuleToString");
    void (*unload)(void *) = dlsym(CUCompilerLLVM(), "LLVMDisposeModule");
    void (*discard)(char *) = dlsym(CUCompilerLLVM(), "LLVMDisposeMessage");
    if (!create || !dispose || !buffer || !release || !parse || !print || !unload || !discard)
        return nil;
    NSString *source = nil;
    void *ctx = create();
    if (!ctx)
        return nil;
    if (handler)
        handler(ctx, diagnostic, NULL);
    if (opaque)
        opaque(ctx, 1);
    void *bytes = buffer(bitcode.bytes, bitcode.length, "Cuprum");
    void *module = NULL;
    if (bytes && !parse(ctx, bytes, &module) && module) {
        char *ir = print(module);
        CUDevice *device = CUGetDevice();
        if (ir && device && device->properties.vendorID == 0x8086 &&
            strstr(ir, "air.front_facing")) {
            widenFacingSelects(CUCompilerLLVM(), ctx, module);
            discard(ir);
            ir = print(module);
        }
        if (ir) {
            if (strchr(ir, '*'))
                opaquePointers(ir);
            source = [NSString stringWithUTF8String:ir];
            discard(ir);
        }
        unload(module);
    }
    if (bytes)
        release(bytes);
    dispose(ctx);
    return source;
}

// https://github.com/nullmoth/nvidia-macos-driver/blob/87e524ab36f12d17c04626d6cf7fc3bde1cc63e4/translator/wrapper/src/lib.rs
typedef int (*Translate)(const char *, const char *, const uint32_t *, const uint32_t *,
                         const uint8_t *const *, size_t, uint8_t **, size_t *, char *, size_t);
static Translate translate, reflect;
static int (*linkExterns)(const char *, const char *const *, size_t, uint8_t **, size_t *, char *,
                          size_t);
static void (*releaseResult)(uint8_t *, size_t);
static void (*setLengths)(const uint32_t *, uint32_t);
static void (*setSamples)(uint32_t);
static uint32_t (*setLayout)(const uint32_t *, uint32_t);
static NSString *cacheDirectory, *readOnlyDirectory;
static void *translator;
static uint32_t capabilities;

// The sandbox lets access() succeed on a folder that it does not let the process open.
static BOOL canRead(NSString *directory) {
    int file = directory ? open(directory.fileSystemRepresentation, O_RDONLY | O_CLOEXEC) : -1;
    return file >= 0 && !close(file);
}

// A sandbox can allow reads of the user's cache but deny new entries.
static BOOL canCreateEntry(NSString *directory) {
    char path[PATH_MAX];
    NSString *probe = [directory stringByAppendingPathComponent:@".probe.XXXXXX"];
    if (![probe getFileSystemRepresentation:path maxLength:sizeof(path)])
        return NO;
    int file = mkstemp(path);
    if (file < 0)
        return NO;
    unlink(path);
    close(file);
    return YES;
}

static BOOL loadTranslator(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      NSString *path = CUResourcePath(@"libnvmtl_translate.dylib");
      if (!path)
          return;
      // Cuprum binds individual textures, not the translator's set 2 heap and binding 640 table.
      if (setenv("NVMTL_NO_BINDLESS_ALL", "1", 1))
          return;
      void *library = dlopen(path.fileSystemRepresentation, RTLD_LOCAL | RTLD_NOW);
      if (!library)
          return;
      translator = library;
      translate = dlsym(library, "nvmtl_translate_fc");
      reflect = dlsym(library, "nvmtl_reflect_fc");
      linkExterns = dlsym(library, "nvmtl_link_externs");
      releaseResult = dlsym(library, "nvmtl_translate_free");
      setLengths = dlsym(library, "nvmtl_translate_set_threadgroup_lengths");
      setSamples = dlsym(library, "nvmtl_translate_set_raster_sample_count");
      setLayout = dlsym(library, "nvmtl_translate_set_kernel_stage_in");
      void (*setCaps)(uint32_t) = dlsym(library, "nvmtl_translate_set_caps");
      CUDevice *device = CUGetDevice();
      if (setCaps && device) {
          VkPhysicalDeviceFeatures features;
          vkGetPhysicalDeviceFeatures(device->physical, &features);
          capabilities = 4; // No rasterisation rate maps.
          if (features.shaderStorageImageReadWithoutFormat)
              capabilities |= 1;
          if (features.shaderStorageImageWriteWithoutFormat)
              capabilities |= 2;
          setCaps(capabilities);
      }
      // Atomic cache writes trigger fatal WebContent sandbox denials on Catalina through Monterey.
      int darwin = CUDarwinVersion();
      if (darwin >= 19 && darwin <= 21 && !strcmp(getprogname(), "com.apple.WebKit.WebContent"))
          return;
      NSFileManager *fm = [NSFileManager defaultManager];
      NSURL *base = [fm URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
      NSString *directory = [base.path stringByAppendingPathComponent:@"Cuprum/Shaders"];
      if (directory)
          [fm createDirectoryAtPath:directory
              withIntermediateDirectories:YES
                               attributes:@{
                                   NSFilePosixPermissions : @0700
                               }
                                    error:NULL];
      if (canRead(directory)) {
          if (canCreateEntry(directory)) {
              cacheDirectory = directory;
              return;
          }
          readOnlyDirectory = directory;
      }
      char own[PATH_MAX];
      if (confstr(_CS_DARWIN_USER_CACHE_DIR, own, sizeof(own))) {
          // WebContent may use only its own cache folder. Its sandbox denies the mkdirat call that
          // NSFileManager makes.
          NSString *parent = [@(own) stringByAppendingPathComponent:@"Cuprum"];
          directory = [parent stringByAppendingPathComponent:@"Shaders"];
          mkdir(parent.fileSystemRepresentation, 0700);
          mkdir(directory.fileSystemRepresentation, 0700);
          if (canRead(directory))
              cacheDirectory = directory;
      }
    });
    return translate && reflect && linkExterns && releaseResult && setLengths && setSamples &&
           setLayout;
}

NSString *CULink(NSString *source, NSArray<NSString *> *modules) {
    if (!modules.count)
        return source;
    if (!loadTranslator())
        return nil;
    const char **strings = calloc(modules.count, sizeof(char *));
    if (!strings)
        return nil;
    for (NSUInteger i = 0; i < modules.count; i++)
        strings[i] = modules[i].UTF8String;
    uint8_t *result = NULL;
    size_t length = 0;
    int status = linkExterns(source.UTF8String, strings, modules.count, &result, &length, NULL, 0);
    free(strings);
    if (status)
        return nil;
    NSString *linked = [NSString stringWithUTF8String:(char *)result];
    releaseResult(result, length);
    return linked;
}

NSString *CULinkVisible(CUFunction *function, NSArray<CUFunction *> *functions) {
    if (!loadTranslator())
        return nil;
    int (*refs)(const char *, uint8_t **, size_t *, char *, size_t) =
        dlsym(translator, "nvmtl_visible_refs");
    int (*link)(const char *, const char *, const char *const *, const char *const *, size_t,
                uint8_t **, size_t *, char *, size_t) = dlsym(translator, "nvmtl_link_visible");
    uint8_t *result = NULL;
    size_t length = 0;
    if (!refs || !link || refs(function.source.UTF8String, &result, &length, NULL, 0))
        return nil;
    NSArray *names = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:result
                                                                            length:length]
                                                     options:0
                                                       error:NULL];
    releaseResult(result, length);
    NSUInteger n = MIN(functions.count, names.count);
    if (!n)
        return CULink(function.source, [functions valueForKey:@"source"]);
    const char **symbols = calloc(2 * n, sizeof(char *));
    if (!symbols)
        return nil;
    for (NSUInteger i = 0; i < n; i++) {
        // The code can call the functions in another order than the descriptor lists them.
        NSUInteger match = [[functions valueForKey:@"name"] indexOfObject:names[i]];
        symbols[i] = [names[i] UTF8String];
        symbols[i + n] = functions[match == NSNotFound ? i : match].source.UTF8String;
    }
    int status = link(function.source.UTF8String, function.stage.UTF8String, symbols, symbols + n,
                      n, &result, &length, NULL, 0);
    free(symbols);
    if (status)
        return nil;
    NSString *linked = [NSString stringWithUTF8String:(char *)result];
    releaseResult(result, length);
    return linked;
}

static NSData *layoutWords(MTLStageInputOutputDescriptor *desc) {
    if (!desc)
        return [NSData data];
    uint32_t words[2 + 4 * 31 * 2] = {0};
    NSUInteger pos = 1;
    uint32_t mask = 0;
    for (unsigned i = 0; i < 31; i++) {
        MTLAttributeDescriptor *a = desc.attributes[i];
        if (!a.format)
            continue;
        if (a.bufferIndex >= 31)
            return nil;
        words[0]++;
        words[pos++] = i;
        words[pos++] = (uint32_t)a.bufferIndex;
        words[pos++] = (uint32_t)a.offset;
        words[pos++] = (uint32_t)a.format;
        mask |= 1u << a.bufferIndex;
    }
    NSUInteger count = pos++;
    for (unsigned i = 0; i < 31; i++) {
        if (!(mask & (1u << i)))
            continue;
        MTLBufferLayoutDescriptor *b = desc.layouts[i];
        words[count]++;
        words[pos++] = i;
        words[pos++] = (uint32_t)b.stride;
        words[pos++] = (uint32_t)b.stepFunction;
        words[pos++] = (uint32_t)b.stepRate;
    }
    return [NSData dataWithBytes:words length:pos * sizeof(uint32_t)];
}

static VkSamplerAddressMode addressMode(NSString *value) {
    if ([value isEqual:@"Repeat"])
        return VK_SAMPLER_ADDRESS_MODE_REPEAT;
    if ([value isEqual:@"MirroredRepeat"])
        return VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT;
    if ([value isEqual:@"ClampToBorder"] || [value isEqual:@"ClampToZero"])
        return VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_BORDER;
    return VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
}

static VkSampler staticSampler(VkDevice device, NSDictionary *state) {
    // The translator divides static pixel coordinates by the texture dimensions.
    // Vulkan must sample the resulting normalised coordinates.
    VkSamplerCreateInfo descriptor = {
        .sType = VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
        .minFilter =
            [state[@"min_filter"] isEqual:@"Linear"] ? VK_FILTER_LINEAR : VK_FILTER_NEAREST,
        .magFilter =
            [state[@"mag_filter"] isEqual:@"Linear"] ? VK_FILTER_LINEAR : VK_FILTER_NEAREST,
        .mipmapMode = [state[@"mip_filter"] isEqual:@"Linear"] ? VK_SAMPLER_MIPMAP_MODE_LINEAR
                                                               : VK_SAMPLER_MIPMAP_MODE_NEAREST,
        .addressModeU = addressMode(state[@"address_mode_s"]),
        .addressModeV = addressMode(state[@"address_mode_t"]),
        .addressModeW = addressMode(state[@"address_mode_r"]),
        .mipLodBias = [state[@"lod_bias"] floatValue],
        .borderColor = [state[@"border_color"] isEqual:@"OpaqueBlack"]
                           ? VK_BORDER_COLOR_FLOAT_OPAQUE_BLACK
                       : [state[@"border_color"] isEqual:@"OpaqueWhite"]
                           ? VK_BORDER_COLOR_FLOAT_OPAQUE_WHITE
                           : VK_BORDER_COLOR_FLOAT_TRANSPARENT_BLACK};
    if (![state[@"mip_filter"] isEqual:@"None"] && ![state[@"coordinates"] isEqual:@"Pixel"]) {
        descriptor.minLod = [state[@"lod_min_clamp"] floatValue];
        descriptor.maxLod = [state[@"lod_max_clamp"] floatValue];
    }
    NSArray *compare = @[
        @"Never", @"Less", @"Equal", @"LessEqual", @"Greater", @"NotEqual", @"GreaterEqual",
        @"Always"
    ];
    NSUInteger op = [compare indexOfObject:state[@"compare_function"] ?: @"None"];
    if (op != NSNotFound && op != MTLCompareFunctionNever) {
        descriptor.compareEnable = VK_TRUE;
        descriptor.compareOp = (VkCompareOp)op;
    }
    VkSampler sampler;
    return vkCreateSampler(device, &descriptor, NULL, &sampler) == VK_SUCCESS ? sampler
                                                                              : VK_NULL_HANDLE;
}

@implementation CUShader {
    CUDevice *gpu;
}
- (void)dealloc {
    for (NSUInteger i = 0; i < bindingCount; i++)
        if (bindings[i].sampler)
            vkDestroySampler(gpu->vk, bindings[i].sampler, NULL);
    if (module)
        vkDestroyShaderModule(gpu->vk, module, NULL);
    free(bindings);
}

- (instancetype)initWithDevice:(CUDevice *)device
                          code:(NSData *)code
                    reflection:(NSDictionary *)info
                      fragment:(BOOL)fragment {
    self = [super init];
    if (!self || !device || code.length < 20 || code.length % 4 ||
        memcmp(code.bytes, "\x03\x02\x23\x07", 4))
        return nil;
    gpu = device;
    _reflection = info;
    entry = @"main";
    NSMutableData *blob = [code mutableCopy];
    uint32_t *words = blob.mutableBytes;
    size_t count = blob.length / 4;
    NSMutableIndexSet *used = [NSMutableIndexSet indexSet];
    // Mesa's Gen9 compiler makes 32-wide 16-bit multiply-adds, which write the wrong pixels inside
    // a branch and hang the GPU when they set a flag. Split Fma, FMix and OpDot, then keep every
    // multiplication and addition separate with NoContraction.
    BOOL separate = device->properties.vendorID == 0x8086;
    uint32_t glsl = 0;
    NSMutableIndexSet *half = [NSMutableIndexSet indexSet];
    NSMutableDictionary<NSNumber *, NSNumber *> *vectors = [NSMutableDictionary dictionary];
    NSMutableData *exact = [NSMutableData data];
    size_t annotations = 0;
    BOOL fetch = NO;
    for (size_t i = 5; i < count;) {
        uint32_t width = words[i] >> 16, op = words[i] & 65535;
        if (!width || width > count - i)
            return nil;
        if (op == FC_OpEntryPoint && width >= 3)
            _evaluatesPatches = words[i + 1] == 2;
        if (op == FC_OpDecorate && !annotations)
            annotations = i;
        if ((op == FC_OpTypeFloat && width >= 3 && words[i + 2] == 16) ||
            (op == FC_OpTypeVector && width >= 4 && [half containsIndex:words[i + 2]]))
            [half addIndex:words[i + 1]];
        // Map each 16-bit vector type to its component count, and each value to its vector type.
        if (separate && width >= 3 && [half containsIndex:words[i + 1]]) {
            if (op == FC_OpTypeVector)
                vectors[@(words[i + 1])] = @(words[i + 3]);
            else if (vectors[@(words[i + 1])])
                vectors[@(words[i + 2])] = @(words[i + 1]);
        }
        if (op == 11 && width >= 6 && !memcmp(&words[i + 2], "GLSL.std.450", 13))
            glsl = words[i + 1]; // OpExtInstImport
        if (separate && op == 12 && width == 8 && words[i + 3] == glsl &&
            (words[i + 4] == 46 || words[i + 4] == 50) && [half containsIndex:words[i + 1]]) {
            uint32_t type = words[i + 1], result = words[i + 2], next = words[3];
            uint32_t x = words[i + 5], y = words[i + 6], z = words[i + 7];
            // FMix is x + (y - x) * z. Fma is x * y + z.
            uint32_t mix[] = {5u << 16 | 131, type, next,     y,    x,
                              5u << 16 | 133, type, next + 1, next, z,
                              5u << 16 | 129, type, result,   x,    next + 1};
            uint32_t fma[] = {5u << 16 | 133, type, next,   x,    y,
                              5u << 16 | 129, type, result, next, z};
            BOOL mixes = words[i + 4] == 46;
            words[3] += mixes ? 2 : 1;
            [blob replaceBytesInRange:NSMakeRange(i * 4, 32)
                            withBytes:mixes ? mix : fma
                               length:mixes ? sizeof(mix) : sizeof(fma)];
            words = blob.mutableBytes;
            count = blob.length / 4;
            continue;
        }
        NSNumber *vector = op == 148 && width == 5 ? vectors[@(words[i + 3])] : nil;
        if (vector) {
            // OpDot is a component-wise product, then the sum of its components.
            uint32_t type = words[i + 1], result = words[i + 2], next = words[3];
            uint32_t size = vectors[vector].unsignedIntValue, sum = next + 1;
            uint32_t product[] = {5u << 16 | 133, vector.unsignedIntValue, next, words[i + 3],
                                  words[i + 4]};
            NSMutableData *dot = [NSMutableData dataWithBytes:product length:sizeof(product)];
            for (uint32_t k = 0; k < size; k++)
                [dot appendBytes:(uint32_t[]){5u << 16 | 81, type, next + 1 + k, next, k}
                          length:20]; // OpCompositeExtract
            for (uint32_t k = 1; k < size; k++) {
                uint32_t total = k == size - 1 ? result : next + size + k;
                [dot appendBytes:(uint32_t[]){5u << 16 | 129, type, total, sum, next + 1 + k}
                          length:20];
                sum = total;
            }
            words[3] += 2 * size - 1;
            [blob replaceBytesInRange:NSMakeRange(i * 4, 20) withBytes:dot.bytes length:dot.length];
            words = blob.mutableBytes;
            count = blob.length / 4;
            continue;
        }
        // OpFAdd and OpFSub
        if (separate && (op == 129 || op == 131) && width >= 5 && [half containsIndex:words[i + 1]])
            [exact appendBytes:(uint32_t[]){3u << 16 | FC_OpDecorate, words[i + 2], 42}
                        length:12]; // NoContraction
        if (op == FC_OpDecorate && width >= 4) {
            switch (words[i + 2]) {
            case 33:
                [used addIndex:words[i + 3]];
                break; // Binding
            case 34:
                words[i + 3] = fragment;
                break; // DescriptorSet
            case 40:
                words[i + 3] &= ~(1u | 2u | 16u);
                break; // FPFastMathMode: preserve NaN and infinity.
            case FC_DEC_INPUT_ATTACHMENT_INDEX:
                fetch = YES;
                break;
            }
        }
        i += width;
    }
    if (annotations && exact.length) {
        [blob replaceBytesInRange:NSMakeRange(annotations * 4, 0)
                        withBytes:exact.bytes
                           length:exact.length];
        words = blob.mutableBytes;
        count = blob.length / 4;
    }
    if (fetch) {
        uint32_t *converted = nvmtl_spirv_fetch_to_texture(words, count, &count);
        if (!converted) {
            os_log_error(OS_LOG_DEFAULT, "CuprumMetal: cannot convert framebuffer fetch");
            return nil;
        }
        blob = [NSMutableData dataWithBytesNoCopy:converted length:count * 4 freeWhenDone:YES];
    }
    bindings = calloc(used.count, sizeof(CUBinding));
    if (used.count && !bindings)
        return nil;
    if (info[@"bindings"] && ![info[@"bindings"] isKindOfClass:NSArray.class])
        return nil;
    for (NSDictionary *item in info[@"bindings"]) {
        if (![item isKindOfClass:NSDictionary.class] ||
            ![item[@"kind"] isKindOfClass:NSString.class])
            return nil;
        NSDictionary *location = item[@"descriptor"];
        if (![location isKindOfClass:NSDictionary.class])
            continue;
        uint32_t number = [location[@"binding"] unsignedIntValue];
        if (![used containsIndex:number])
            continue;
        [used removeIndex:number];
        CUBinding *b = &bindings[bindingCount++];
        b->binding = number;
        b->set = fragment;
        b->index = [item[@"metal_index"] unsignedIntValue];
        b->count = [location[@"count"] unsignedIntValue] ?: 1;
        if ([item[@"declared_size"] isKindOfClass:NSNumber.class])
            b->size = [item[@"declared_size"] unsignedIntValue];
        NSString *kind = item[@"kind"];
        NSDictionary *shape = item[@"texture_shape"];
        if (![shape isKindOfClass:NSDictionary.class])
            shape = nil;
        BOOL array = [shape[@"arrayed"] boolValue];
        NSString *dimension = shape[@"dimension"];
        b->textureType = array ? MTLTextureType2DArray : MTLTextureType2D;
        if ([dimension isEqual:@"D1"])
            b->textureType = array ? MTLTextureType1DArray : MTLTextureType1D;
        if ([dimension isEqual:@"Cube"])
            b->textureType = array ? MTLTextureTypeCubeArray : MTLTextureTypeCube;
        if ([dimension isEqual:@"D3"])
            b->textureType = MTLTextureType3D;
        if ([shape[@"multisampled"] boolValue])
            b->textureType = array ? MTLTextureType2DMultisampleArray : MTLTextureType2DMultisample;
        b->component = [shape[@"component"] isEqual:@"Uint"]   ? MTLDataTypeUInt
                       : [shape[@"component"] isEqual:@"Sint"] ? MTLDataTypeInt
                                                               : MTLDataTypeFloat;
        if ([kind containsString:@"Sampler"]) {
            b->type = VK_DESCRIPTOR_TYPE_SAMPLER;
            if ([item[@"static_sampler"] isKindOfClass:NSDictionary.class]) {
                b->sampler = staticSampler(gpu->vk, item[@"static_sampler"]);
                if (!b->sampler)
                    return nil;
            }
        } else if ([kind isEqual:@"EmbeddedArgBufferTexture"]) {
            // https://github.com/nullmoth/nvidia-macos-driver/blob/87e524ab36f12d17c04626d6cf7fc3bde1cc63e4/translator/translator/src/reflect/mod.rs
            NSDictionary *source = item[@"embedded_source"];
            if (![source isKindOfClass:NSDictionary.class] ||
                ![source[@"buffer_index"] isKindOfClass:NSNumber.class] ||
                ![source[@"field_offset"] isKindOfClass:NSNumber.class] ||
                [source[@"buffer_index"] unsignedLongLongValue] >= 32 ||
                [source[@"field_offset"] unsignedLongLongValue] > UINT32_MAX)
                return nil;
            b->embedded = YES;
            b->bufferIndex = [source[@"buffer_index"] unsignedIntValue];
            b->fieldOffset = [source[@"field_offset"] unsignedIntValue];
            b->writable = [item[@"access"] isEqual:@"Storage"];
            b->type =
                b->writable ? VK_DESCRIPTOR_TYPE_STORAGE_IMAGE : VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE;
        } else if ([kind isEqual:@"StorageImage"]) {
            b->type = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
            b->writable = YES;
        } else if ([kind containsString:@"Texture"] || [kind isEqual:@"ColorInput"]) {
            b->type = VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE;
            b->fetch = [kind isEqual:@"ColorInput"];
        } else {
            b->type = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
            b->writable = ![item[@"access"] isEqual:@"ReadOnly"];
        }
    }
    // Stage inputs are synthesised by the translator after the ordinary AIR reflection pass.
    for (NSUInteger n = used.firstIndex; n != NSNotFound; n = [used indexGreaterThanIndex:n]) {
        CUBinding *b = &bindings[bindingCount++];
        b->set = fragment;
        b->binding = (uint32_t)n;
        b->count = 1;
        b->component = MTLDataTypeFloat;
        b->textureType = MTLTextureType2D;
        if (n < 32) {
            b->type = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
            b->index = (uint32_t)n;
            b->writable = YES;
        } else if (n < 160) {
            b->type = VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE;
            b->index = (uint32_t)n - 32;
        } else if (n < 192) {
            b->type = VK_DESCRIPTOR_TYPE_SAMPLER;
            b->index = (uint32_t)n - 160;
        } else if (n < 200) {
            b->type = VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE;
            b->fetch = YES;
            b->index = (uint32_t)n - 192;
        } else if (n >= 480 && n < 608) {
            b->type = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
            b->index = (uint32_t)n - 480;
            b->writable = YES;
        } else {
            os_log_error(OS_LOG_DEFAULT, "CuprumMetal: unsupported shader binding %lu",
                         (unsigned long)n);
            return nil;
        }
    }
    _spirv = blob;
    VkShaderModuleCreateInfo descriptor = {.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
                                           .codeSize = blob.length,
                                           .pCode = blob.bytes};
    VkResult result = vkCreateShaderModule(gpu->vk, &descriptor, NULL, &module);
    if (result != VK_SUCCESS) {
        os_log_error(OS_LOG_DEFAULT, "CuprumMetal: vkCreateShaderModule failed: %d", result);
        return nil;
    }
    return self;
}
@end

static NSString *cacheKey(NSArray *inputs) {
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:inputs
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:NULL];
    if (!data || data.length > UINT32_MAX)
        return nil;
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *key = [NSMutableString string];
    for (int i = 0; i < sizeof(digest); i++)
        [key appendFormat:@"%02x", digest[i]];
    return key;
}

static NSArray *validatedEntry(NSString *key, NSArray *saved) {
    if (saved.count == 3 && [saved[0] isKindOfClass:NSData.class] &&
        [saved[1] isKindOfClass:NSData.class] &&
        [saved[2] isEqual:cacheKey(@[ key, saved[0], saved[1] ])])
        return saved;
    return nil;
}

static NSCache *archives(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      cache = [NSCache new];
      cache.countLimit = 2048;
    });
    return cache;
}

void CURegisterShaders(NSDictionary *entries) {
    for (NSString *key in entries) {
        if ([entries[key] isKindOfClass:NSArray.class])
            [archives() setObject:entries[key] forKey:key];
    }
}

CUShader *CUCompile(CUFunction *function, NSUInteger samples, const uint32_t *lengths,
                    MTLStageInputOutputDescriptor *stageIn, NSError **error) {
    if (error)
        *error = nil;
    if (!loadTranslator() || !function.source.length)
        return CUShaderError(error, @"No translator or AIR module");
    NSData *layout = layoutWords(stageIn);
    if (!layout)
        return CUShaderError(error, @"Invalid kernel stage input");
    NSData *memory =
        lengths ? [NSData dataWithBytes:lengths length:32 * sizeof(uint32_t)] : [NSData data];
    NSArray *keys =
        [function.constants.allKeys sortedArrayUsingSelector:@selector(compare:)] ?: @[];
    NSArray<NSData *> *values =
        [function.constants objectsForKeys:keys notFoundMarker:[NSData data]] ?: @[];
    static NSCache *cache;
    static dispatch_once_t once;
    static NSDate *version;
    dispatch_once(&once, ^{
      cache = [NSCache new];
      cache.countLimit = 768;
      version = [[[NSFileManager defaultManager]
          attributesOfItemAtPath:CUResourcePath(@"libnvmtl_translate.dylib")
                           error:NULL] fileModificationDate];
    });
    NSString *key = cacheKey(@[
        @2, version ?: @0, @(capabilities), function.source, function.stage, @(samples), keys,
        values, memory, layout
    ]);
    if (!key)
        return CUShaderError(error, @"Invalid shader input");
    CUShader *shader = [cache objectForKey:key];
    if (shader)
        return shader;

    NSString *path = [cacheDirectory stringByAppendingPathComponent:key];
    NSArray *saved = validatedEntry(key, [archives() objectForKey:key]);
    if (!saved && path)
        saved = validatedEntry(key, [NSArray arrayWithContentsOfFile:path]);
    if (!saved && readOnlyDirectory) {
        NSString *fallback = [readOnlyDirectory stringByAppendingPathComponent:key];
        saved = validatedEntry(key, [NSArray arrayWithContentsOfFile:fallback]);
    }
    NSData *code = saved[0], *json = saved[1];
    BOOL miss = !code;
    if (miss) {
        if (!setLayout(layout.bytes, (uint32_t)(layout.length / 4)))
            return CUShaderError(
                error,
                [NSString stringWithFormat:@"%@: unsupported kernel stage input", function.name]);
        setSamples((uint32_t)samples);
        setLengths(memory.bytes, (uint32_t)(memory.length / 4));
        NSUInteger n = keys.count;
        __attribute__((objc_precise_lifetime)) NSMutableData *storage =
            [NSMutableData dataWithLength:MAX(1, n) * (2 * sizeof(uint32_t) + sizeof(void *))];
        uint32_t *indices = storage.mutableBytes, *sizes = indices + n;
        const uint8_t **payloads = (const uint8_t **)(sizes + n);
        for (NSUInteger i = 0; i < n; i++) {
            indices[i] = [keys[i] unsignedIntValue];
            sizes[i] = (uint32_t)values[i].length;
            payloads[i] = values[i].bytes;
        }
        char reason[1024] = {0};
        for (int pass = 0; pass < 2; pass++) {
            uint8_t *bytes = NULL;
            size_t length = 0;
            int status = (pass ? reflect : translate)(
                function.source.UTF8String, function.stage.UTF8String, indices, sizes, payloads, n,
                &bytes, &length, reason, sizeof(reason));
            if (status)
                break;
            NSData *result = [NSData dataWithBytes:bytes length:length];
            releaseResult(bytes, length);
            if (pass)
                json = result;
            else
                code = result;
        }
        setLayout(NULL, 0);
        setSamples(0);
        setLengths(NULL, 0);
        if (!code)
            return CUShaderError(error,
                                 [NSString stringWithFormat:@"%@: %s", function.name, reason]);
        if (!json)
            json = [@"{}" dataUsingEncoding:NSUTF8StringEncoding];
    }
    NSDictionary *info = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    if (![info isKindOfClass:NSDictionary.class])
        return CUShaderError(error, @"Invalid shader reflection");
    shader = [[CUShader alloc] initWithDevice:(CUDevice *)function.device
                                         code:code
                                   reflection:info
                                     fragment:function.functionType == MTLFunctionTypeFragment];
    if (!shader)
        return CUShaderError(
            error, [NSString stringWithFormat:@"Invalid shader module: %@", function.name]);
    shader.cacheKey = key;
    shader.cacheEntry = miss ? @[ code, json, cacheKey(@[ key, code, json ]) ] : saved;
    [cache setObject:shader forKey:key];
    if (miss && path) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
          NSData *file =
              [NSPropertyListSerialization dataWithPropertyList:shader.cacheEntry
                                                         format:NSPropertyListBinaryFormat_v1_0
                                                        options:0
                                                          error:NULL];
          // The WebContent sandbox allows open and write. A partial file fails its checksum.
          int out =
              open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
          if (out < 0)
              return;
          write(out, file.bytes, file.length);
          close(out);
        });
    }
    return shader;
}
