// SPDX-License-Identifier: GPL-3.0-only
// IOFramebuffer interface:
// https://github.com/apple-oss-distributions/IOGraphics/blob/main/IOGraphicsFamily/IOKit/graphics/IOFramebuffer.h
#include <IOKit/IOLib.h>
#include <IOKit/IOBufferMemoryDescriptor.h>
#include <IOKit/graphics/IOFramebuffer.h>
#include <IOKit/IOWorkLoop.h>
#include <IOKit/IOTimerEventSource.h>
#include <pexpert/pexpert.h>
#include "Presentation.hpp"
#include "../../vendor/nullmoth/kexts/NVRM/accel/nv_iop_pixel.h"

struct Resolution {
    uint32_t width, height;
    uint32_t size() const { return width * height * 4; }
};

class CuprumGPUFramebuffer : public IOFramebuffer {
    OSDeclareDefaultStructors(CuprumGPUFramebuffer);
    Resolution modes[11] = {{1024, 768},  {1280, 800},  {1440, 900},  {1680, 1050}, {1920, 1080},
                            {1920, 1200}, {2560, 1440}, {2560, 1600}, {2880, 1800}, {3840, 2160}};
    IOItemCount count = 10;
    IODisplayModeID preferred = 2, current = 0;
    OSData *edid = nullptr;
    IOBufferMemoryDescriptor *screen = nullptr;
    IOPhysicalAddress physical = 0;
    struct Interrupt {
        IOFBInterruptProc proc;
        OSObject *target;
        void *ref;
        bool enabled;
    } clients[4] = {};
    IORecursiveLock *interrupts = nullptr;
    IOLock *display = nullptr;
    IOLock *wakeLock = nullptr;
    IOWorkLoop *clockLoop = nullptr, *copyLoop = nullptr;
    IOTimerEventSource *clockTimer = nullptr, *copyTimer = nullptr;
    IOTimerEventSource *completion = nullptr;
    uint32_t cursor[64 * 64] = {}, hotX = 0, hotY = 0;
    bool cursorSet = false, active = false, showingBlob = false;
    uint64_t since = 0, lastShown = 0, presents = 0, dropped = 0, failures = 0, ticks = 0;
    CuprumFlipRequest pending[8] = {};
    static void vblank(OSObject *, IOTimerEventSource *);
    static void update(OSObject *, IOTimerEventSource *);
    IOReturn present(CuprumPlane &);
    IOReturn select(CuprumFlipRequest &);
    void preferHiDPI();
    bool valid(IODisplayModeID id) const { return id && id <= count; }
    IOReturn command(const char *name, void *a = nullptr, void *b = nullptr, void *c = nullptr,
                     void *d = nullptr) {
        IOService *nub = getProvider();
        return nub ? nub->callPlatformFunction(name, false, a, b, c, d) : kIOReturnOffline;
    }
    IOReturn flush() {
        const Resolution &m = modes[current - 1];
        return command("cuprum.flush", nullptr, nullptr, (void *)(uintptr_t)m.width,
                       (void *)(uintptr_t)m.height);
    }
    void tearDown();

  public:
    bool start(IOService *) override;
    void stop(IOService *) override;
    void free() override;
    IOReturn enableController() override {
        return setDisplayMode(current ? current : preferred, 0);
    }
    bool isConsoleDevice() override { return false; }
    IODeviceMemory *getApertureRange(IOPixelAperture a) override {
        if (a != kIOFBSystemAperture || !physical)
            return nullptr;
        return IODeviceMemory::withRange(physical,
                                         modes[(current ? current : preferred) - 1].size());
    }
    IODeviceMemory *getVRAMRange() override {
        return physical ? IODeviceMemory::withRange(physical, screen->getLength()) : nullptr;
    }
    const char *getPixelFormats() override { return IO32BitDirectPixels "\0"; }
    IOItemCount getDisplayModeCount() override { return count; }
    IOReturn getDisplayModes(IODisplayModeID *ids) override {
        if (!ids)
            return kIOReturnBadArgument;
        for (IOItemCount i = 0; i < count; ++i)
            ids[i] = i + 1;
        return kIOReturnSuccess;
    }
    IOReturn getInformationForDisplayMode(IODisplayModeID, IODisplayModeInformation *) override;
    UInt64 getPixelFormatsForDisplayMode(IODisplayModeID, IOIndex) override { return 0; }
    IOReturn getPixelInformation(IODisplayModeID, IOIndex, IOPixelAperture,
                                 IOPixelInformation *) override;
    IOReturn getCurrentDisplayMode(IODisplayModeID *id, IOIndex *depth) override {
        if (id)
            *id = current ? current : preferred;
        if (depth)
            *depth = 0;
        return kIOReturnSuccess;
    }
    IOReturn getStartupDisplayMode(IODisplayModeID *id, IOIndex *depth) override {
        if (id)
            *id = preferred;
        if (depth)
            *depth = 0;
        return kIOReturnSuccess;
    }
    IOReturn setDisplayMode(IODisplayModeID, IOIndex) override;
    IOReturn getTimingInfoForDisplayMode(IODisplayModeID, IOTimingInformation *) override;
    IOItemCount getConnectionCount() override { return 1; }
    IOReturn getAttribute(IOSelect key, uintptr_t *value) override {
        if (key != kIOHardwareCursorAttribute)
            return IOFramebuffer::getAttribute(key, value);
        if (value)
            *value = 1;
        return kIOReturnSuccess;
    }
    IOReturn getAttributeForConnection(IOIndex, IOSelect, uintptr_t *) override;
    IOReturn setAttributeForConnection(IOIndex i, IOSelect key, uintptr_t value) override {
        if (!i && (key == kConnectionEnable || key == kConnectionCheckEnable))
            return kIOReturnSuccess;
        return IOFramebuffer::setAttributeForConnection(i, key, value);
    }
    bool hasDDCConnect(IOIndex i) override { return !i && edid && edid->getLength() >= 128; }
    IOReturn getDDCBlock(IOIndex, UInt32, IOSelect, IOOptionBits, UInt8 *, IOByteCount *) override;
    IOReturn setCursorImage(void *) override;
    IOReturn setCursorState(SInt32, SInt32, bool) override;
    IOReturn registerForInterruptType(IOSelect, IOFBInterruptProc, OSObject *, void *,
                                      void **) override;
    IOReturn unregisterInterrupt(void *) override;
    IOReturn setInterruptState(void *, UInt32) override;
    using IOFramebuffer::callPlatformFunction;
    IOReturn callPlatformFunction(const OSSymbol *, bool, void *, void *, void *, void *) override;
};
OSDefineMetaClassAndStructors(CuprumGPUFramebuffer, IOFramebuffer);

// IOPresentment selects a backend from the framebuffer class name.
#ifdef CUPRUM_CATALINA
class CuprumGPUFramebufferAMD : public CuprumGPUFramebuffer {
    OSDeclareDefaultStructors(CuprumGPUFramebufferAMD);
};
OSDefineMetaClassAndStructors(CuprumGPUFramebufferAMD, CuprumGPUFramebuffer);
#else
class CuprumGPUFramebufferAppleParavirt : public CuprumGPUFramebuffer {
    OSDeclareDefaultStructors(CuprumGPUFramebufferAppleParavirt);
};
OSDefineMetaClassAndStructors(CuprumGPUFramebufferAppleParavirt, CuprumGPUFramebuffer);
#endif

bool CuprumGPUFramebuffer::start(IOService *provider) {
    uint32_t disabled = 0;
    if (PE_parse_boot_argn("cuprumoff", &disabled, sizeof(disabled)) && disabled)
        return false;
    display = IOLockAlloc();
    interrupts = IORecursiveLockAlloc();
    wakeLock = IOLockAlloc();
    if (!display || !interrupts || !wakeLock)
        return false;
    Resolution requested = {};
    if (command("cuprum.preferredSize", &requested.width, &requested.height) == kIOReturnSuccess &&
        requested.width && requested.width <= 3840 && requested.height &&
        requested.height <= 2400) {
        IOItemCount i = 0;
        while (i < count &&
               (modes[i].width != requested.width || modes[i].height != requested.height))
            ++i;
        if (i == count)
            modes[count++] = requested;
        preferred = i + 1;
    }
    for (unsigned pass = 0; pass < 2; ++pass) {
        uint32_t bytes = 0;
        for (unsigned i = 0; i < count; ++i)
            if (modes[i].size() > bytes)
                bytes = modes[i].size();
        screen = IOBufferMemoryDescriptor::inTaskWithPhysicalMask(
            kernel_task, kIODirectionInOut | kIOMemoryPhysicallyContiguous, bytes, ~4095ULL);
        if (screen && screen->prepare() == kIOReturnSuccess)
            break;
        OSSafeReleaseNULL(screen);
        count = 6;
        if (preferred > count)
            preferred = 2;
    }
    if (!screen)
        return false;
    physical = screen->getPhysicalSegment(0, nullptr, kIOMemoryMapperNone);
    if (!physical)
        return false;
    bzero(screen->getBytesNoCopy(), screen->getLength());
    if (command("cuprum.copyEDID", &edid) == kIOReturnSuccess)
        preferHiDPI();
    clockLoop = IOWorkLoop::workLoop();
    copyLoop = IOWorkLoop::workLoop();
    clockTimer = IOTimerEventSource::timerEventSource(this, vblank);
    copyTimer = IOTimerEventSource::timerEventSource(this, update);
    completion = IOTimerEventSource::timerEventSource(this, update);
    setProperty("IOFBDependentID", 0x4355505200000001ULL, 64);
    setProperty("IOFBDependentIndex", 0ULL, 32);
    if (!clockLoop || !copyLoop || !clockTimer || !copyTimer || !completion ||
        clockLoop->addEventSource(clockTimer) != kIOReturnSuccess ||
        copyLoop->addEventSource(copyTimer) != kIOReturnSuccess ||
        copyLoop->addEventSource(completion) != kIOReturnSuccess ||
        !IOFramebuffer::start(provider)) {
        tearDown();
        return false;
    }
    clockTimer->setTimeoutUS(16667);
    copyTimer->setTimeoutMS(16);
    return true;
}

void CuprumGPUFramebuffer::tearDown() {
    IOLockLock(display);
    active = false;
    bzero(pending, sizeof(pending));
    IOLockUnlock(display);
    IOLockLock(wakeLock);
    auto *ready = completion;
    completion = nullptr;
    IOLockUnlock(wakeLock);
    if (ready && copyLoop) {
        ready->cancelTimeout();
        copyLoop->removeEventSource(ready);
    }
    OSSafeReleaseNULL(ready);
    if (clockTimer && clockLoop) {
        clockTimer->cancelTimeout();
        clockLoop->removeEventSource(clockTimer);
    }
    if (copyTimer && copyLoop) {
        copyTimer->cancelTimeout();
        copyLoop->removeEventSource(copyTimer);
    }
    OSSafeReleaseNULL(clockTimer);
    OSSafeReleaseNULL(copyTimer);
    OSSafeReleaseNULL(clockLoop);
    OSSafeReleaseNULL(copyLoop);
    IOLockLock(display);
    if (current)
        command("cuprum.disableScanout");
    current = 0;
    IOLockUnlock(display);
}

void CuprumGPUFramebuffer::stop(IOService *provider) {
    tearDown();
    IOFramebuffer::stop(provider);
}
void CuprumGPUFramebuffer::free() {
    if (screen)
        screen->complete();
    OSSafeReleaseNULL(screen);
    OSSafeReleaseNULL(edid);
    if (display)
        IOLockFree(display);
    if (wakeLock)
        IOLockFree(wakeLock);
    if (interrupts)
        IORecursiveLockFree(interrupts);
    IOFramebuffer::free();
}

IOReturn CuprumGPUFramebuffer::setDisplayMode(IODisplayModeID id, IOIndex depth) {
    if (!valid(id) || depth)
        return kIOReturnBadArgument;
    const Resolution &m = modes[id - 1];
    IOLockLock(display);
    IOReturn rc = command("cuprum.setScanout", screen, (void *)(uintptr_t)m.width,
                          (void *)(uintptr_t)m.height, (void *)(uintptr_t)(m.width * 4));
    if (rc == kIOReturnSuccess) {
        current = id;
        setProperty("CuprumGPUWidth", m.width, 32);
        setProperty("CuprumGPUHeight", m.height, 32);
        since = mach_absolute_time();
        showingBlob = false;
        for (auto &p : pending)
            if (p.surface) {
                p.surface = 0;
                ++dropped;
            }
        flush();
    }
    IOLockUnlock(display);
    return rc;
}
IOReturn CuprumGPUFramebuffer::getInformationForDisplayMode(IODisplayModeID id,
                                                            IODisplayModeInformation *out) {
    if (!valid(id) || !out)
        return kIOReturnBadArgument;
    *out = {};
    out->nominalWidth = modes[id - 1].width;
    out->nominalHeight = modes[id - 1].height;
    out->refreshRate = 60 << 16;
    out->flags = kDisplayModeValidFlag | kDisplayModeSafeFlag;
    if (out->nominalWidth >= 2560)
        out->flags |= kDisplayModeValidForHiResFlag;
    if (id == preferred)
        out->flags |= kDisplayModeDefaultFlag;
    return kIOReturnSuccess;
}
IOReturn CuprumGPUFramebuffer::getPixelInformation(IODisplayModeID id, IOIndex depth,
                                                   IOPixelAperture aperture,
                                                   IOPixelInformation *out) {
    if (!valid(id) || !out || depth || aperture != kIOFBSystemAperture)
        return kIOReturnBadArgument;
    *out = {};
    out->activeWidth = modes[id - 1].width;
    out->activeHeight = modes[id - 1].height;
    out->bytesPerRow = 4 * out->activeWidth;
    out->pixelType = kIORGBDirectPixels;
    out->bitsPerPixel = 32;
    out->componentCount = 3;
    out->bitsPerComponent = 8;
    for (unsigned i = 0; i < 3; ++i)
        out->componentMasks[i] = 255u << (16 - 8 * i);
    strlcpy(out->pixelFormat, IO32BitDirectPixels, sizeof(out->pixelFormat));
    return kIOReturnSuccess;
}

IOReturn CuprumGPUFramebuffer::getTimingInfoForDisplayMode(IODisplayModeID id,
                                                           IOTimingInformation *out) {
    if (!valid(id) || !out)
        return kIOReturnBadArgument;
    *out = {};
    out->appleTimingID = kIOTimingIDApple_FixedRateLCD;
    out->flags = kIODetailedTimingValid;
    auto &timing = out->detailedInfo.v2;
    timing.verticalActive = modes[id - 1].height;
    timing.horizontalActive = modes[id - 1].width;
    timing.verticalBlanking = 30;
    timing.verticalSyncOffset = 3;
    timing.verticalSyncPulseWidth = 6;
    timing.horizontalBlanking = 160;
    timing.horizontalSyncOffset = 48;
    timing.horizontalSyncPulseWidth = 32;
    timing.minPixelClock = timing.maxPixelClock = timing.pixelClock =
        60ULL * (timing.horizontalActive + 160) * (timing.verticalActive + 30);
    return kIOReturnSuccess;
}

void CuprumGPUFramebuffer::preferHiDPI() {
    if (!hasDDCConnect(0))
        return;
    const auto *raw = static_cast<const uint8_t *>(edid->getBytesNoCopy());
    if (!raw[54] && !raw[55])
        return;
    const Resolution &base = modes[preferred - 1];
    const uint32_t w = base.width * 2, h = base.height * 2;
    unsigned i = 0;
    while (i < count && (modes[i].width != w || modes[i].height != h))
        ++i;
    if (i == count || w < 2560)
        return;
    OSData *copy = OSData::withBytes(raw, edid->getLength());
    if (!copy)
        return;
    auto *bytes = static_cast<uint8_t *>(const_cast<void *>(copy->getBytesNoCopy()));
    // VESA CVT reduced blanking: 460 us vertical blank and 250 kHz clock steps.
    uint32_t blank = 1 + h * 460 * 60 / (1000000 - 460 * 60);
    uint32_t clock = ((w + 160) * (h + blank) * 60 / 250000) * 25;
    bytes[54] = clock;
    bytes[55] = clock >> 8;
    bytes[56] = w;
    bytes[57] = 160;
    bytes[58] = (w >> 8) << 4;
    bytes[59] = h;
    bytes[60] = blank;
    bytes[61] = (h >> 8) << 4 | (blank >> 8);
    bytes[62] = 48;
    bytes[63] = 32;
    bytes[64] = 0x30 | (w * 9 == h * 16 ? 5 : 6);
    bytes[65] = 0;
    bytes[71] = 0x1a;
    bytes[127] = 0;
    for (unsigned n = 0; n < 127; ++n)
        bytes[127] -= bytes[n];
    edid->release();
    edid = copy;
    // Keep the startup mode and the default flag in step with the first EDID timing.
    preferred = i + 1;
    setProperty("CuprumGPUDoubledMode", kOSBooleanTrue);
}

IOReturn CuprumGPUFramebuffer::getDDCBlock(IOIndex index, UInt32 n, IOSelect type, IOOptionBits,
                                           UInt8 *block, IOByteCount *size) {
    if (!hasDDCConnect(index) || type != kIODDCBlockTypeEDID || !n || n > edid->getLength() / 128 ||
        !block || !size || *size < 128)
        return kIOReturnBadArgument;
    memcpy(block, edid->getBytesNoCopy((n - 1) * 128, 128), 128);
    *size = 128;
    return kIOReturnSuccess;
}

IOReturn CuprumGPUFramebuffer::getAttributeForConnection(IOIndex index, IOSelect key,
                                                         uintptr_t *value) {
    if (index)
        return kIOReturnBadArgument;
    switch (key) {
    case kConnectionSupportsHLDDCSense:
        return hasDDCConnect(index) ? kIOReturnSuccess : kIOReturnUnsupported;
    case kConnectionFlags:
    case kConnectionDisplayParameterCount:
        if (value)
            *value = 0;
        return kIOReturnSuccess;
    case kConnectionEnable:
    case kConnectionCheckEnable:
        if (value)
            *value = 1;
        return kIOReturnSuccess;
    default:
        return IOFramebuffer::getAttributeForConnection(index, key, value);
    }
}

IOReturn CuprumGPUFramebuffer::setCursorImage(void *image) {
    IOHardwareCursorDescriptor format = {};
    format.majorVersion = kHardwareCursorDescriptorMajorVersion;
    format.width = format.height = 64;
    format.bitDepth = 32;
    IOHardwareCursorInfo info = {};
    info.majorVersion = kHardwareCursorInfoMajorVersion;
    info.hardwareCursorData = reinterpret_cast<UInt8 *>(cursor);
    bzero(cursor, sizeof(cursor));
    if (!convertCursorImage(image, &format, &info) || info.cursorWidth > 64 ||
        info.cursorHeight > 64)
        return kIOReturnUnsupported;
    uint32_t rgb = 0;
    PE_parse_boot_argn("cuprumcursorrgb", &rgb, sizeof(rgb));
    // Expand backwards because convertCursorImage writes tightly packed, premultiplied ARGB.
    for (unsigned y = info.cursorHeight; y > 0; --y) {
        for (unsigned x = 64; x > 0; --x) {
            unsigned px = x > info.cursorWidth ? 0 : cursor[(y - 1) * info.cursorWidth + x - 1];
            unsigned alpha = px >> 24, result = 0;
            if (alpha) {
                for (unsigned channel = 0; channel < 3; ++channel) {
                    unsigned value = ((px >> (8 * channel)) & 255) * 255 / alpha;
                    result |= (value > 255 ? 255 : value) << (8 * (rgb ? channel : 2 - channel));
                }
                if (!result && alpha < 255 && alpha >= 128)
                    alpha = 127;
            }
            cursor[(y - 1) * 64 + x - 1] = (alpha << 24) | result;
        }
    }
    hotX = info.cursorHotSpotX;
    hotY = info.cursorHotSpotY;
    IOReturn rc =
        command("cuprum.setCursor", cursor, (void *)(uintptr_t)hotX, (void *)(uintptr_t)hotY);
    cursorSet = !rc;
    return rc;
}

IOReturn CuprumGPUFramebuffer::setCursorState(SInt32 x, SInt32 y, bool visible) {
    if (!cursorSet)
        return kIOReturnNotReady;
    int64_t hx = int64_t(x) + hotX, hy = int64_t(y) + hotY;
    return command("cuprum.moveCursor", (void *)(hx > 0 ? hx : 0), (void *)(hy > 0 ? hy : 0),
                   (void *)(uintptr_t)visible);
}

IOReturn CuprumGPUFramebuffer::registerForInterruptType(IOSelect type, IOFBInterruptProc proc,
                                                        OSObject *target, void *ref, void **token) {
    if (type != kIOFBVBLInterruptType)
        return IOFramebuffer::registerForInterruptType(type, proc, target, ref, token);
    if (!proc || !token)
        return kIOReturnBadArgument;
    IORecursiveLockLock(interrupts);
    for (auto &slot : clients)
        if (!slot.proc) {
            slot = {proc, target, ref, true};
            *token = &slot;
            IORecursiveLockUnlock(interrupts);
            return kIOReturnSuccess;
        }
    IORecursiveLockUnlock(interrupts);
    return kIOReturnNoResources;
}

IOReturn CuprumGPUFramebuffer::unregisterInterrupt(void *token) {
    for (auto &slot : clients)
        if (&slot == token) {
            IORecursiveLockLock(interrupts);
            slot = {};
            IORecursiveLockUnlock(interrupts);
            return kIOReturnSuccess;
        }
    return IOFramebuffer::unregisterInterrupt(token);
}

IOReturn CuprumGPUFramebuffer::setInterruptState(void *token, UInt32 state) {
    for (auto &slot : clients)
        if (&slot == token) {
            IORecursiveLockLock(interrupts);
            slot.enabled = state;
            IORecursiveLockUnlock(interrupts);
            return kIOReturnSuccess;
        }
    return IOFramebuffer::setInterruptState(token, state);
}

void CuprumGPUFramebuffer::vblank(OSObject *owner, IOTimerEventSource *timer) {
    auto *fb = static_cast<CuprumGPUFramebuffer *>(owner);
    timer->setTimeoutUS(16667);
    IORecursiveLockLock(fb->interrupts);
    for (const auto &slot : fb->clients)
        if (slot.enabled && slot.proc)
            slot.proc(slot.target, slot.ref);
    IORecursiveLockUnlock(fb->interrupts);
    if (++fb->ticks % 60 == 0)
        fb->setProperty("CuprumGPUVBLCount", fb->ticks, 64);
}

IOReturn CuprumGPUFramebuffer::select(CuprumFlipRequest &flip) {
    if (!current || !active)
        return kIOReturnOffline;
    const auto &m = modes[current - 1];
    if (flip.transactionAbs <= since || flip.transactionAbs <= lastShown || flip.width != m.width ||
        flip.height != m.height) {
        flip.superseded = true;
        return kIOReturnAborted;
    }
    IOReturn rc = command("cuprum.scanoutTwin", &flip);
    if (!rc && !flip.superseded) {
        showingBlob = true;
        lastShown = flip.transactionAbs;
        setProperty("CuprumGPUShownSurface", flip.surface, 32);
        ++presents;
    }
    return rc;
}

void CuprumGPUFramebuffer::update(OSObject *owner, IOTimerEventSource *timer) {
    auto *fb = static_cast<CuprumGPUFramebuffer *>(owner);
    IOLockLock(fb->display);
    for (auto &entry : fb->pending) {
        if (!entry.surface)
            continue;
        IOReturn rc = fb->select(entry);
        if (entry.superseded || rc == kIOReturnNotFound)
            ++fb->dropped;
        else if (rc == kIOReturnNotReady)
            continue;
        else if (rc)
            ++fb->failures;
        entry.surface = 0;
    }
    if (timer == fb->copyTimer) {
        if (fb->current && !fb->showingBlob)
            fb->flush();
        fb->setProperty("CuprumGPUPipePresents", fb->presents, 64);
        fb->setProperty("CuprumGPUSuperseded", fb->dropped, 64);
        fb->setProperty("CuprumGPUFlipErrors", fb->failures, 64);
        timer->setTimeoutMS(16);
    }
    IOLockUnlock(fb->display);
}

IOReturn CuprumGPUFramebuffer::present(CuprumPlane &plane) {
    auto &request = plane.flip;
    if (!current || !active)
        return kIOReturnNotReady;
    const auto &m = modes[current - 1];
    if (request.transactionAbs <= since || request.transactionAbs <= lastShown ||
        request.width != m.width || request.height != m.height) {
        ++dropped;
        return kIOReturnSuccess;
    }
    if (request.frame) {
        IOReturn rc = select(request);
        if (request.superseded || rc == kIOReturnNotFound) {
            ++dropped;
            return kIOReturnSuccess;
        }
        if (rc != kIOReturnNotReady) {
            if (rc)
                ++failures;
            return rc;
        }
        // Queue one generation per IOSurface. Never fall back to an unfinished CPU copy.
        auto *slot = &pending[0];
        for (auto &entry : pending) {
            if (entry.surface == request.surface) {
                if (entry.transactionAbs >= request.transactionAbs) {
                    ++dropped;
                    return kIOReturnSuccess;
                }
                slot = &entry;
                break;
            }
            if (!entry.surface || (slot->surface && entry.transactionAbs < slot->transactionAbs))
                slot = &entry;
        }
        if (slot->surface)
            ++dropped;
        *slot = request;
        return kIOReturnSuccess;
    }
    IOMemoryDescriptor *md = plane.memory;
    const uint64_t length = uint64_t(plane.stride) * m.height;
    if (!md || plane.stride < m.width * NV_IOP_BYTES_PER_PIXEL(plane.format) ||
        length > md->getLength())
        return kIOReturnBadArgument;
    IOReturn rc = md->prepare();
    if (rc)
        return rc;
    IOMemoryMap *mapping = md->map(kIOMapReadOnly);
    rc = kIOReturnNoMemory;
    if (mapping && mapping->getLength() >= length) {
        auto *dst = static_cast<unsigned *>(screen->getBytesNoCopy());
        auto *src = reinterpret_cast<const uint8_t *>(mapping->getVirtualAddress());
        rc = kIOReturnSuccess;
        for (uint32_t y = 0; y < m.height; ++y) {
            if (nv_iop_convert_row(
                    dst + y * m.width,
                    reinterpret_cast<const unsigned *>(src + uint64_t(y) * plane.stride), m.width,
                    plane.format, 0)) {
                rc = kIOReturnUnsupported;
                break;
            }
        }
        if (!rc && showingBlob)
            rc = command("cuprum.restoreScanout");
        if (!rc) {
            showingBlob = false;
            rc = flush();
        }
        if (!rc) {
            lastShown = request.transactionAbs;
            setProperty("CuprumGPUShownSurface", request.surface, 32);
            ++presents;
        }
    }
    OSSafeReleaseNULL(mapping);
    md->complete();
    return rc;
}

IOReturn CuprumGPUFramebuffer::callPlatformFunction(const OSSymbol *key, bool wait, void *a,
                                                    void *b, void *c, void *d) {
    // The user client still owns its lock. Do not call the transport from this thread.
    if (key->isEqualTo("cuprum.wake")) {
        IOLockLock(wakeLock);
        if (completion)
            completion->setTimeoutUS(1);
        IOLockUnlock(wakeLock);
        return kIOReturnSuccess;
    }
    bool enable = key->isEqualTo("cuprum.pipe");
    if (!enable && !key->isEqualTo("cuprum.present") && !key->isEqualTo("cuprum.backing"))
        return IOFramebuffer::callPlatformFunction(key, wait, a, b, c, d);
    // Capture the generation before waiting behind a host scanout or mode switch.
    if (a && key->isEqualTo("cuprum.present")) {
        auto &flip = static_cast<CuprumPlane *>(a)->flip;
        if (flip.surface) {
            IOReturn lookup =
                command("cuprum.twinFor", (void *)(uintptr_t)flip.surface, &flip.frame);
            if (lookup && lookup != kIOReturnNotFound)
                return lookup;
        }
    }
    IOLockLock(display);
    IOReturn rc = kIOReturnSuccess;
    if (enable) {
        active = a != nullptr;
        if (!active) {
            bzero(pending, sizeof(pending));
            if (showingBlob)
                rc = command("cuprum.restoreScanout");
            if (!rc)
                showingBlob = false;
        }
    } else if (!a)
        rc = kIOReturnBadArgument;
    else if (key->isEqualTo("cuprum.backing")) {
        screen->retain();
        *static_cast<IOBufferMemoryDescriptor **>(a) = screen;
    } else
        rc = present(*static_cast<CuprumPlane *>(a));
    IOLockUnlock(display);
    return rc;
}
