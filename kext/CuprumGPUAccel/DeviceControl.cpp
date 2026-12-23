// SPDX-License-Identifier: GPL-3.0-only
// AGDC attribute layouts:
// https://github.com/nullmoth/nvidia-macos-driver/tree/9b26f2568be635f99f492371d9d409112d43a1a7/kexts/NVRMAGDC
#include <IOKit/IOLib.h>
#include <IOKit/graphics/IOFramebuffer.h>
#include <sys/kauth.h>
#include "AppleGraphicsDeviceControl_re.h"

class CuprumDeviceControl : public AppleGraphicsDeviceControl {
    OSDeclareDefaultStructors(CuprumDeviceControl);

  public:
    IOFramebuffer *display = nullptr;
    using AppleGraphicsDeviceControl::vendor_doDeviceAttribute;
    IOReturn vendor_doDeviceAttribute(unsigned, unsigned long *, unsigned long, unsigned long *,
                                      unsigned long *, IOExternalMethodArguments *) override;
    void free() override {
        OSSafeReleaseNULL(display);
        AppleGraphicsDeviceControl::free();
    }
};
OSDefineMetaClassAndStructors(CuprumDeviceControl, AppleGraphicsDeviceControl);

IOService *startDeviceControl(IOService *pci, IOFramebuffer *display) {
    auto *service = OSTypeAlloc(CuprumDeviceControl);
    if (!service)
        return nullptr;
    if (service->init() && service->attach(pci)) {
        display->retain();
        service->display = display;
        if (service->start(pci))
            return service;
        service->detach(pci);
    }
    service->release();
    return nullptr;
}

IOReturn CuprumDeviceControl::vendor_doDeviceAttribute(unsigned cmd, unsigned long *input,
                                                       unsigned long size, unsigned long *output,
                                                       unsigned long *capacity,
                                                       IOExternalMethodArguments *args) {
    if (cmd == 3 && input && size == 4) {
        setProperty("CuprumGPUInitFlags", *reinterpret_cast<uint32_t *>(input), 32);
        return kIOReturnSuccess;
    }
    if (!output || !capacity)
        return kIOReturnBadArgument;
    auto *words = reinterpret_cast<uint32_t *>(output);
    auto *data = reinterpret_cast<uint8_t *>(output);
    switch (cmd) {
    case 1:
        if (*capacity != 44)
            return kIOReturnBadArgument;
        bzero(output, 44);
        words[0] = 0x30000;
        strlcpy(reinterpret_cast<char *>(data + 4), "CuprumGPU", 32);
        words[9] = 0x1050106b;
        words[10] = 2;
        return kIOReturnSuccess;
    case 3:
        if (*capacity != 4)
            return kIOReturnBadArgument;
        words[0] = 3;
        return kIOReturnSuccess;
    case 0x980: {
        if (*capacity != 220)
            return kIOReturnBadArgument;
        bzero(output, 220);
        words[0] = 2;
        for (unsigned i = 8; i <= 12; ++i)
            words[i] = 1;
        // AGDC calls us on the requesting thread. It converts these objects into
        // registry IDs in filtered_doDeviceAttribute before copying the map out.
        uid_t uid = kauth_cred_getuid(kauth_cred_get());
        if (current_task() == kernel_task || uid == 0 || uid == 88) {
            IOService *objects[] = {getProvider(), display};
            memcpy(words + 13, objects, sizeof(objects));
            if (args)
                setProperty("CuprumGPUMapFramebufferID", display->getRegistryEntryID(), 64);
        }
        return kIOReturnSuccess;
    }
    case 0x925:
        if (!input || size != 12 || *capacity < 12)
            return kIOReturnBadArgument;
        memmove(output, input, 8);
        words[2] = (words[0] == 1 && display && !display->isInactive());
        *capacity = 12;
        return kIOReturnSuccess;
    case 0x921:
    case 0x711:
        break;
    default:
        return kIOReturnUnsupported;
    }
    if (!input || size != *capacity || size != (cmd == 0x921 ? 0xb0 : 0x196c))
        return kIOReturnBadArgument;
    if (!display || display->isInactive())
        return kIOReturnNotReady;
    IODisplayModeID mode = 0;
    IOIndex depth = 0;
    IOTimingInformation info = {};
    if (display->getCurrentDisplayMode(&mode, &depth) ||
        display->getTimingInfoForDisplayMode(mode, &info))
        return kIOReturnNotReady;
    auto &t = info.detailedInfo.v2;
    uint32_t selector[2];
    memcpy(selector, input, sizeof(selector));
    if (selector[0] || (cmd == 0x711 && selector[1] != 0x10))
        return kIOReturnUnsupported;
    bzero(output, size);
    if (cmd == 0x711) {
        words[1] = selector[1];
        words[2] = 1;
        words[3] = 0x80004;
        // One capability entry, with matching input and output limits.
        for (unsigned n = 0; n < 2; ++n) {
            auto *limits = words + 3 + (0x1c + n * 0x188) / 4;
            limits[0] = 1;
            limits[2] = limits[4] = t.verticalActive;
            limits[3] = limits[5] = t.horizontalActive;
            limits[6] = 0x70007;
        }
    } else {
        words[1] = UINT32_MAX;
        words[2] = 11;
        const uint64_t clocks[] = {t.pixelClock, t.minPixelClock, t.maxPixelClock};
        memcpy(data + 44, clocks, sizeof(clocks));
        const uint32_t timing[] = {t.horizontalActive,     t.horizontalBlanking,
                                   t.horizontalSyncOffset, t.horizontalSyncPulseWidth,
                                   t.verticalActive,       t.verticalBlanking,
                                   t.verticalSyncOffset,   t.verticalSyncPulseWidth};
        memcpy(data + 68, timing, sizeof(timing));
        words[33] = 1;
        words[35] = 0x20001;
        words[36] = 0x10001;
        words[41] = words[43] = 1;
    }
    return kIOReturnSuccess;
}
