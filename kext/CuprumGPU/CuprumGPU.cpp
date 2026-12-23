// SPDX-License-Identifier: GPL-3.0-only
#include "CuprumGPU.hpp"
#include "DisplayAPI.hpp"
#include <IOKit/IOLib.h>
#include <IOKit/pci/IOPCIDevice.h>
#include <pexpert/pexpert.h>

class CuprumDisplay : public IOService {
  OSDeclareDefaultStructors(CuprumDisplay) public
      : IOReturn callPlatformFunction(const OSSymbol *key, bool wait, void *a, void *b, void *c,
                                      void *d) override {
        if (!strncmp(key->getCStringNoCopy(), "cuprum.", 7)) {
            auto provider = getProvider();
            return provider ? provider->callPlatformFunction(key, wait, a, b, c, d)
                            : kIOReturnOffline;
        }
        return IOService::callPlatformFunction(key, wait, a, b, c, d);
    }
};

// Keep the firmware framebuffer driver from attaching to the same PCI device.
class CuprumFramebufferSlot : public IOService {
  OSDeclareDefaultStructors(CuprumFramebufferSlot) public
      : IOService *probe(IOService *, SInt32 *) override;
};

OSDefineMetaClassAndStructors(CuprumGPU, IOService)
    OSDefineMetaClassAndStructors(CuprumDisplay, IOService)
        OSDefineMetaClassAndStructors(CuprumFramebufferSlot, IOService)

            static bool matchGraphics(IOService *provider) {
    int off = 0;
    if (PE_parse_boot_argn("cuprumoff", &off, sizeof(off)) && off)
        return false;
    auto device = OSDynamicCast(IOPCIDevice, provider);
    if (!device || device->configRead32(0) != 0x10501af4)
        return false;

    // Recovery and the installer lack the auxiliary extensions that take over the display.
    auto chosen = IORegistryEntry::fromPath("IODeviceTree:/chosen");
    if (!chosen)
        return true;
    auto name = OSDynamicCast(OSData, chosen->getProperty("booter-name"));
    bool installer =
        name && name->getLength() >= 12 && !memcmp(name->getBytesNoCopy(), "bootbase.efi", 12);
    bool recovery = chosen->getProperty("boot-ramdmg-extents") != nullptr;
    chosen->release();
    return !installer && !recovery;
}

IOService *CuprumGPU::probe(IOService *provider, SInt32 *score) {
    return matchGraphics(provider) ? IOService::probe(provider, score) : nullptr;
}

IOService *CuprumFramebufferSlot::probe(IOService *provider, SInt32 *score) {
    return matchGraphics(provider) ? IOService::probe(provider, score) : nullptr;
}

bool CuprumGPU::start(IOService *provider) {
    auto fail = [this, provider](const char *stage) {
        provider->setProperty("CuprumGPUStartFailure", stage);
        IOLog("CuprumGPU: start failed at %s\n", stage);
        if (surfacesReady)
            shutdown();
        return false;
    };
    if (!IOService::start(provider))
        return fail("IOService");
    pci = OSDynamicCast(IOPCIDevice, provider);
    queueLock = IOLockAlloc();
    displayLock = IOLockAlloc();
    if (!pci || !queueLock || !displayLock || !surfaces.init(this))
        return fail("driver state");
    surfacesReady = true;
    // The accelerator also binds directly to this provider. Do not open it exclusively.
    pci->setMemoryEnable(true);
    pci->setBusMasterEnable(true);
    if (!discover())
        return fail("PCI capabilities and host memory");
    if (!initialise())
        return fail("virtio features and queues");
    if (!venusProbe())
        return fail("Venus capset and context");
    queryDisplay();
    if (!features())
        return fail("display query");
    setProperty("Venus", 1, 32);
    setProperty("HostVisibleBytes", windowSize, 64);
    auto display = new CuprumDisplay;
    if (!display || !display->init() || !display->attach(this) || !display->start(this)) {
        if (display && display->getProvider() == this)
            display->detach(this);
        OSSafeReleaseNULL(display);
        return fail("display service");
    }
    provider->removeProperty("CuprumGPUStartFailure");
    registerService();
    display->registerService();
    display->release();
    return true;
}

void CuprumGPU::stop(IOService *provider) {
    shutdown();
    IOService::stop(provider);
}

IOReturn CuprumGPU::callPlatformFunction(const OSSymbol *key, bool wait, void *a, void *b, void *c,
                                         void *d) {
    if (strncmp(key->getCStringNoCopy(), "cuprum.", 7))
        return IOService::callPlatformFunction(key, wait, a, b, c, d);
    if (!features() || isInactive())
        return kIOReturnOffline;
    if (key->isEqualTo("cuprum.preferredSize")) {
        if (!a || !b)
            return kIOReturnBadArgument;
        *static_cast<uint32_t *>(a) = preferredWidth;
        *static_cast<uint32_t *>(b) = preferredHeight;
        return kIOReturnSuccess;
    }
    if (key->isEqualTo("cuprum.copyEDID")) {
        if (!a || !edid)
            return kIOReturnNotFound;
        edid->retain();
        *static_cast<OSData **>(a) = edid;
        return kIOReturnSuccess;
    }
    if (key->isEqualTo("cuprum.newClient"))
        return makeClient(static_cast<task_t>(a), static_cast<IOUserClient **>(b));
    if (key->isEqualTo("cuprum.log") && a) {
        IOLog("CuprumGPU: %s\n", static_cast<const char *>(a));
        return kIOReturnSuccess;
    }
    if (key->isEqualTo("cuprum.twinFor") && b) {
        auto frame = surfaces.submitted(uintptr_t(a));
        *static_cast<uint64_t *>(b) = frame;
        return frame ? kIOReturnSuccess : kIOReturnNotFound;
    }
    if (key->isEqualTo("cuprum.scanoutTwin") && a) {
        auto &request = *static_cast<CuprumFlipRequest *>(a);
        auto result = surfaces.present(request.surface, request.frame, request.width,
                                       request.height, request.transactionAbs);
        IOLockLock(displayLock);
        request.superseded = request.transactionAbs && modeset > request.transactionAbs;
        IOLockUnlock(displayLock);
        return result;
    }
    if (key->isEqualTo("cuprum.restoreScanout"))
        return restoreScanout() ? kIOReturnSuccess : kIOReturnIOError;
    if (key->isEqualTo("cuprum.scanoutBlob"))
        return setScanoutBlob(uintptr_t(a), uintptr_t(b), uintptr_t(c), uintptr_t(d), 0)
                   ? kIOReturnSuccess
                   : kIOReturnIOError;

    IOLockLock(displayLock);
    bool ok = false;
    if (key->isEqualTo("cuprum.setScanout") && a)
        ok = scanout(static_cast<IOBufferMemoryDescriptor *>(a), uintptr_t(b), uintptr_t(c),
                     uintptr_t(d));
    else if (key->isEqualTo("cuprum.disableScanout"))
        ok = scanout(nullptr, 0, 0, 0);
    else if (key->isEqualTo("cuprum.flush"))
        ok = flush(uintptr_t(a), uintptr_t(b), uintptr_t(c), uintptr_t(d));
    else if (key->isEqualTo("cuprum.moveCursor")) {
        bool changed = visible != bool(c);
        visible = bool(c);
        cursorX = uintptr_t(a);
        cursorY = uintptr_t(b);
        ok = cursorAction(changed);
    } else if (key->isEqualTo("cuprum.setCursor") && a && uintptr_t(b) < 64 && uintptr_t(c) < 64) {
        if (!cursor)
            cursor = IOBufferMemoryDescriptor::withOptions(kIODirectionOut | kIOMemoryMapperNone,
                                                           64 * 64 * 4, 4096);
        if (cursor) {
            memcpy(cursor->getBytesNoCopy(), a, 64 * 64 * 4);
            hotX = uintptr_t(b);
            hotY = uintptr_t(c);
            ok = cursorAction(true);
        }
    } else {
        IOLockUnlock(displayLock);
        return kIOReturnUnsupported;
    }
    IOLockUnlock(displayLock);
    return ok ? kIOReturnSuccess : kIOReturnIOError;
}
