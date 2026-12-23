// SPDX-License-Identifier: GPL-3.0-only
// Based on plugin/NVMTLGL.m, Copyright (c) 2026 NullMoth Systems.
// https://github.com/nullmoth/nvidia-macos-driver/blob/9b26f2568be635f99f492371d9d409112d43a1a7/plugin/NVMTLGL.m
#import "Shader.h"
#include <dlfcn.h>

NSData *CUCompileGL(NSData *ir, NSData *pluginData, NSData **pluginReturn) {
    static void *(*generate)(void *, const void *, size_t, void *, size_t, void **, size_t *);
    static void *(*contextCreate)(void), *(*serialise)(void *);
    static const void *(*bytes)(void *);
    static size_t (*length)(void *);
    static void (*releaseBuffer)(void *), (*releaseModule)(void *), (*releaseContext)(void *);
    static NSObject *compiler;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      void *llvm = CUCompilerLLVM();
      NSString *path = CUCompilerGLPath();
      if (!llvm || !path.length)
          return;
      void *gl = dlopen(path.fileSystemRepresentation, RTLD_LOCAL | RTLD_NOW);
      if (!gl)
          return;
      void (*initialise)(void) = dlsym(gl, "oglCodeGenServiceInitialize");
      generate = dlsym(gl, "oglCodeGenServiceGenerateIRWithPluginDataAndPluginReturnData");
      contextCreate = dlsym(llvm, "LLVMContextCreate");
      serialise = dlsym(llvm, "LLVMWriteBitcodeToMemoryBuffer");
      bytes = dlsym(llvm, "LLVMGetBufferStart");
      length = dlsym(llvm, "LLVMGetBufferSize");
      releaseBuffer = dlsym(llvm, "LLVMDisposeMemoryBuffer");
      releaseModule = dlsym(llvm, "LLVMDisposeModule");
      releaseContext = dlsym(llvm, "LLVMContextDispose");
      if (initialise && generate && contextCreate && serialise && bytes && length &&
          releaseBuffer && releaseModule && releaseContext) {
          initialise();
          compiler = [NSObject new];
      }
    });
    if (!compiler || !ir.length)
        return nil;

    @synchronized(compiler) {
        void *context = contextCreate();
        if (!context)
            return nil;
        NSMutableData *parameters = pluginData.mutableCopy;
        void *metadata = NULL;
        size_t count = 0;
        void *module = generate(context, ir.bytes, ir.length, parameters.mutableBytes,
                                parameters.length, &metadata, &count);
        void *buffer = module ? serialise(module) : NULL;
        NSData *air = buffer ? [NSData dataWithBytes:bytes(buffer) length:length(buffer)] : nil;
        if (pluginReturn) {
            *pluginReturn = metadata && count ? [NSData dataWithBytes:metadata length:count] : nil;
        }
        free(metadata);
        if (buffer)
            releaseBuffer(buffer);
        if (module)
            releaseModule(module);
        releaseContext(context);
        return air;
    }
}
