// SPDX-License-Identifier: GPL-3.0-only
// Protocol type recovery:
// https://github.com/nullmoth/nvidia-macos-driver/blob/9b26f2568be635f99f492371d9d409112d43a1a7/plugin/NVMTLForward.m
#import "Cuprum.h"
#include <objc/runtime.h>
#include <os/log.h>

// Some framework versions send private queries without testing respondsToSelector:.
// Forward only missing messages, without advertising support for those selectors.
@interface CUOptionalMessages : NSObject
@end

static id optionalTarget(id receiver, SEL method, SEL selector) {
    static CUOptionalMessages *target;
    static NSMutableSet *reported;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      target = [CUOptionalMessages new];
      reported = [NSMutableSet set];
    });
    @synchronized(target) {
        NSString *key = [NSString
            stringWithFormat:@"%s.%s", object_getClassName(receiver), sel_getName(selector)];
        if (![reported containsObject:key]) {
            [reported addObject:key];
            os_log(OS_LOG_DEFAULT, "CuprumMetal: unsupported selector %{public}@", key);
        }
    }
    return target;
}

@implementation CUOptionalMessages
+ (void)load {
    const char *setting = getenv("CUPRUM_LENIENT");
    if (setting && !strcmp(setting, "0"))
        return;
    const char *image = class_getImageName(self);
    if (!image)
        return;
    unsigned count = 0;
    const char **classes = objc_copyClassNamesForImage(image, &count);
    for (unsigned i = 0; i < count; ++i) {
        Class cls = objc_lookUpClass(classes[i]);
        if (cls && cls != self)
            class_addMethod(cls, @selector(forwardingTargetForSelector:), (IMP)optionalTarget,
                            "@@::");
    }
    free(classes);
}

- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
    unsigned count = 0;
    Protocol *__unsafe_unretained *protocols = objc_copyProtocolList(&count);
    const char *types = NULL;
    for (unsigned i = 0; i < count && !types; ++i) {
        Protocol *p = protocols[i];
        if (strncmp(protocol_getName(p), "MTL", 3))
            continue;
        types = protocol_getMethodDescription(p, selector, YES, YES).types;
        if (!types)
            types = protocol_getMethodDescription(p, selector, NO, YES).types;
    }
    free(protocols);
    return [NSMethodSignature signatureWithObjCTypes:types ?: "@@:"];
}

- (void)forwardInvocation:(NSInvocation *)invocation {
    NSUInteger size = invocation.methodSignature.methodReturnLength;
    if (size)
        [invocation setReturnValue:[NSMutableData dataWithLength:size].mutableBytes];
}
@end
