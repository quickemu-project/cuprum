// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2)
            return 2;
        NSString *plugin = [NSString stringWithUTF8String:argv[1]];
        if (![@[ @"CuprumMetal", @"CuprumMetalSystem" ] containsObject:plugin])
            return 2;
        io_service_t accelerator =
            IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("CuprumGPUAccel"));
        if (!accelerator)
            return 1;
        // The accelerator checks the guard and current registration under its own lock.
        IOReturn status = IORegistryEntrySetCFProperty(accelerator, CFSTR("MetalPluginName"),
                                                       (__bridge CFStringRef)plugin);
        IOObjectRelease(accelerator);
        if (status)
            fprintf(stderr, "Cannot select %s: IOKit 0x%x\n", argv[1], status);
        return status != kIOReturnSuccess;
    }
}
