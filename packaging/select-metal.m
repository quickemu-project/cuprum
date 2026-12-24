// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#include <unistd.h>

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2)
            return 2;
        NSString *plugin = [NSString stringWithUTF8String:argv[1]];
        if (![@[ @"CuprumMetal", @"CuprumMetalSystem" ] containsObject:plugin])
            return 2;
        // launchd can start the watcher before the accelerator registers. Allow the
        // same 20 seconds as the display hold. The accelerator still checks the guard.
        IOReturn status = kIOReturnNotReady;
        for (unsigned attempt = 0; attempt <= 20 && status == kIOReturnNotReady; ++attempt) {
            if (attempt)
                sleep(1);
            io_service_t accelerator = IOServiceGetMatchingService(
                kIOMainPortDefault, IOServiceMatching("CuprumGPUAccel"));
            if (!accelerator)
                continue;
            status = IORegistryEntrySetCFProperty(accelerator, CFSTR("MetalPluginName"),
                                                  (__bridge CFStringRef)plugin);
            IOObjectRelease(accelerator);
        }
        if (status)
            fprintf(stderr, "Cannot select %s: IOKit 0x%x\n", argv[1], status);
        return status != kIOReturnSuccess;
    }
}
