// SPDX-License-Identifier: GPL-3.0-only
// Family ABI, config and resource fields derived from NullMoth, Copyright (c) 2026 NullMoth
// Systems.
// https://github.com/nullmoth/nvidia-macos-driver/tree/9b26f2568be635f99f492371d9d409112d43a1a7/kexts/NVRM/accel
#include <IOKit/IOLib.h>
#include <IOKit/IOBufferMemoryDescriptor.h>
#include <IOKit/IORangeAllocator.h>
#include <IOKit/IOUserClient.h>
#include <IOKit/IOWorkLoop.h>
#include <IOKit/IOTimerEventSource.h>
#include <IOKit/graphics/IOFramebuffer.h>
#include <libkern/c++/OSSharedPtr.h>
#include <sys/proc.h>
#include <sys/kauth.h>
#include <pexpert/pexpert.h>
#include "IOAccelerator.h"
#include "IOGraphicsAccelerator2.h"
#include "IOAccelEventMachineFast2.h"
#include "IOAccelLegacyDisplayMachine.h"
#include "IOAccelTask.h"
#include "IOAccelMemoryMap.h"
#include "IOAccelResource2.h"
#include "IOAccelSysMemory.h"
#include "IOAccelVidMemory.h"
#include "IOAccelLegacySurface.h"
#include "IOAccelLegacyDisplayPipe.h"
#include "IOAccelGLContext2.h"
#include "IOAccel2DContext2.h"
#include "IOAccelCLContext2.h"
#include "IOAccelVideoContext2.h"
#include "CuprumForward.h"
#include "nvres_fields.h"
#include "CuprumGPUFramebuffer/Presentation.hpp"
#include "VirtioGPUUserAPI.h"

extern IOService *startDeviceControl(IOService *, IOFramebuffer *);
extern IOAccelSysMemory *framebufferMemory(
    IOGraphicsAccelerator2 *, IOAccelResource2 *,
    IOMemoryDescriptor *) __asm("__"
                                "ZN16IOAccelSysMemory20withMemoryDescriptorEP22IOGraphicsAccelerato"
                                "r2P16IOAccelResource2P18IOMemoryDescriptor");

class IOSurface : public OSObject {
  public:
    unsigned getSurfaceID() const;
    unsigned long long getWidth() const;
    unsigned long long getHeight() const;
    unsigned long long getBytesPerRow() const;
    unsigned getPixelFormat() const;
    IOMemoryDescriptor *getMemoryDescriptor() const;
};

class IOSurfaceRoot : public IOService {
  public:
    IOSurface *lookupSurface(unsigned, task_t);
};

class IOAccelDisplayPipeTransaction2 {
  public:
    IOSurface *getPlaneIOSurface(unsigned, unsigned) const;
    OSObject *getPlaneResource(unsigned, unsigned) const;
};

class IOAccelCuprumCarrier : public IOService {
    OSDeclareDefaultStructors(IOAccelCuprumCarrier);

  public:
    IOService *display = nullptr;
    void free() override {
        OSSafeReleaseNULL(display);
        IOService::free();
    }
    using IOService::callPlatformFunction;
    IOReturn callPlatformFunction(const OSSymbol *selector, bool wait, void *a, void *b, void *c,
                                  void *d) override {
        if (selector->isEqualTo("cuprum.wake") && display)
            return display->callPlatformFunction(selector, wait, a, b, c, d);
        if (!selector->isEqualTo("cuprum.validateSurface"))
            return IOService::callPlatformFunction(selector, wait, a, b, c, d);
        if (!a || !b || !c || !d)
            return kIOReturnBadArgument;
        OSDictionary *match = serviceMatching("IOSurfaceRoot");
        if (!match)
            return kIOReturnNoMemory;
        auto *root = static_cast<IOSurfaceRoot *>(copyMatchingService(match));
        match->release();
        if (!root)
            return kIOReturnNotReady;
        auto *surface = root->lookupSurface((uintptr_t)a, static_cast<task_t>(b));
        root->release();
        if (!surface)
            return kIOReturnNotPermitted;
        uint64_t width = surface->getWidth(), height = surface->getHeight();
        if (width > UINT32_MAX || height > UINT32_MAX) {
            surface->release();
            return kIOReturnBadArgument;
        }
        auto *dimensions = static_cast<uint32_t *>(c);
        dimensions[0] = width;
        dimensions[1] = height;
        *static_cast<OSObject **>(d) = surface;
        return kIOReturnSuccess;
    }
};
OSDefineMetaClassAndStructors(IOAccelCuprumCarrier, IOService);

class CuprumEventMachine : public IOAccelEventMachineFast2 {
    OSDeclareDefaultStructors(CuprumEventMachine);
    NM_TAHOE_FWD(CuprumEventMachine);

  public:
    volatile unsigned *stamps = nullptr;
    void writeStamp(int index, vendevtCommandRec *, unsigned value) override {
        if (stamps && unsigned(index) < 4096)
            stamps[index] = value;
    }
    void prepareBarrier(vendevtBarrierRec *) override {}
    void completeBarrier(vendevtBarrierRec *) override {}
    void writeBarrierElement(vendevtBarrierRec *, int, unsigned) override {}
    bool checkGPUProgress() override { return true; }
    bool checkChannelProgress(int) override { return true; }
    void *eventTimeout(int) override { return nullptr; }
};
OSDefineMetaClassAndStructors(CuprumEventMachine, IOAccelEventMachineFast2);

class CuprumDisplayMachine : public IOAccelLegacyDisplayMachine {
    OSDeclareDefaultStructors(CuprumDisplayMachine);
    NM_TAHOE_FWD(CuprumDisplayMachine);

  public:
    IOGraphicsAccelerator2 *owner = nullptr;
    bool displayModeWillChange() override { return true; }
    bool displayModeDidChange() override {
        if (owner)
            owner->enableAccelerator();
        return true;
    }
};
OSDefineMetaClassAndStructors(CuprumDisplayMachine, IOAccelLegacyDisplayMachine);

class CuprumTask : public IOAccelTask {
    OSDeclareDefaultStructors(CuprumTask);
    NM_TAHOE_FWD(CuprumTask);
};
OSDefineMetaClassAndStructors(CuprumTask, IOAccelTask);

class CuprumMemoryMap : public IOAccelMemoryMap {
    OSDeclareDefaultStructors(CuprumMemoryMap);
    NM_TAHOE_FWD(CuprumMemoryMap);

  public:
    // These mappings describe guest memory only. Venus owns the GPU page tables.
    bool commitIntoGPUPageTable() override { return true; }
    void releaseFromGPUPageTable() override {}
    bool updateGPUPageTable() override { return true; }
};
OSDefineMetaClassAndStructors(CuprumMemoryMap, IOAccelMemoryMap);

class CuprumSysMemory : public IOAccelSysMemory {
    OSDeclareDefaultStructors(CuprumSysMemory);
    NM_TAHOE_FWD(CuprumSysMemory);
};
OSDefineMetaClassAndStructors(CuprumSysMemory, IOAccelSysMemory);

static IOBufferMemoryDescriptor *allocateVRAM(uint64_t bytes) {
    auto *pages = IOBufferMemoryDescriptor::inTaskWithPhysicalMask(
        kernel_task, kIODirectionInOut | kIOMemoryPhysicallyContiguous | kIOMemoryMapperNone, bytes,
        ~4095ULL);
    if (!pages)
        return nullptr;
    if (pages->prepare() != kIOReturnSuccess) {
        pages->release();
        return nullptr;
    }
    // IOAccelVidMemory publishes one physical base for the entire allocation.
    IOByteCount span = 0;
    if (!pages->getPhysicalSegment(0, &span, kIOMemoryMapperNone) || span < bytes) {
        pages->complete();
        pages->release();
        return nullptr;
    }
    bzero(pages->getBytesNoCopy(), bytes);
    return pages;
}

class CuprumDisplayReserve;

// A map retains the virtual descriptor, not just its physical storage. Give each
// loan its own descriptor so that an old mapping can never name a new loan.
// https://github.com/apple-oss-distributions/xnu/blob/xnu-7195.141.2/iokit/Kernel/IOMemoryDescriptor.cpp#L5682-L5741
class CuprumDisplayLoan : public IOGeneralMemoryDescriptor {
    OSDeclareDefaultStructors(CuprumDisplayLoan);

  public:
    CuprumDisplayReserve *reserve = nullptr;
    unsigned slot = 0;
    bool prepared = false;
    bool bind(IOBufferMemoryDescriptor *buffer, uint64_t length) {
        IOAddressRange range = {reinterpret_cast<IOVirtualAddress>(buffer->getBytesNoCopy()),
                                length};
        bzero(buffer->getBytesNoCopy(), buffer->getLength());
        prepared = initWithOptions(&range, 1, 0, kernel_task,
                                   kIOMemoryTypeVirtual64 | kIOMemoryMapperNone |
                                       kIOMemoryThreadSafe | kIODirectionInOut) &&
                   prepare() == kIOReturnSuccess;
        return prepared;
    }
    // The general descriptor's copy-on-write override is not exported before Sonoma.
    IOMemoryMap *makeMapping(IOMemoryDescriptor *owner, task_t task, IOVirtualAddress address,
                             IOOptionBits options, IOByteCount offset,
                             IOByteCount length) override {
        return IOMemoryDescriptor::makeMapping(owner, task, address, options, offset, length);
    }
    void free() override;
};
OSDefineMetaClassAndStructors(CuprumDisplayLoan, IOGeneralMemoryDescriptor);

class CuprumDisplayReserve : public OSObject {
    OSDeclareDefaultStructors(CuprumDisplayReserve);
    // Keep three buffers for each display set during account handover.
    static constexpr unsigned count = 6;
    IOBufferMemoryDescriptor *buffers[count] = {};
    bool busy[count] = {};
    uint64_t size = 0, hiDPI = 0;
    unsigned largeCount = 0, reported = 0;

  public:
    IOLock *lock = nullptr;
    bool init() override { return OSObject::init() && (lock = IOLockAlloc()); }
    void fill(IOFramebuffer *fb) {
        IODisplayModeID mode;
        IOIndex depth;
        IOPixelInformation pixels = {};
        if (fb->getStartupDisplayMode(&mode, &depth) ||
            fb->getPixelInformation(mode, depth, kIOFBSystemAperture, &pixels)) {
            IOLog("CuprumGPUAccel: no display mode for VRAM reserve\n");
            return;
        }
        const uint64_t stride = (uint64_t(pixels.bytesPerRow) + 255) & ~255ULL;
        if (!stride || stride > 3840 * 4 || !pixels.activeHeight || pixels.activeHeight > 2400)
            return;
        uint64_t bytes = (stride * pixels.activeHeight + 4095) & ~4095ULL;
        // The base mode can be a fallback when the host reports no size.
        // Keep it eligible for the same reserve as the doubled startup mode.
        if (fb->getProperty("CuprumGPUDoubledMode") == kOSBooleanTrue) {
            hiDPI = bytes;
            const uint64_t pitch = (pixels.bytesPerRow / 2 + 255) & ~255ULL;
            bytes = (pitch * (pixels.activeHeight / 2) + 4095) & ~4095ULL;
        }
        uint64_t capacity = hiDPI ? hiDPI : bytes;
        for (auto &buffer : buffers) {
            buffer = allocateVRAM(capacity);
            if (!buffer && capacity > bytes) {
                IOLog("CuprumGPUAccel: cannot reserve %llu HiDPI bytes\n", capacity);
                capacity = bytes;
                buffer = allocateVRAM(bytes);
            }
            if (!buffer) {
                IOLog("CuprumGPUAccel: cannot reserve %llu display bytes\n", bytes);
                break;
            }
            if (capacity > bytes)
                ++largeCount;
        }
        IOLockLock(lock);
        size = bytes;
        IOLockUnlock(lock);
    }
    IOMemoryDescriptor *take(uint64_t length, uint64_t bytes) {
        IOLockLock(lock);
        const uint64_t normal = size;
        const uint64_t doubled = normal ? hiDPI : 0;
        // Take small buffers first. Never recycle a buffer while an aperture can still map it.
        unsigned limit = bytes == normal ? count : bytes == doubled ? largeCount : 0;
        while (limit) {
            unsigned slot = --limit;
            if (!buffers[slot] || busy[slot])
                continue;
            busy[slot] = true;
            IOLockUnlock(lock);
            auto *loan = OSTypeAlloc(CuprumDisplayLoan);
            if (!loan) {
                giveBack(slot);
                return nullptr;
            }
            retain();
            loan->reserve = this;
            loan->slot = slot;
            if (!loan->bind(buffers[slot], length))
                OSSafeReleaseNULL(loan);
            return loan;
        }
        const unsigned reason = bytes == normal ? 1 : bytes == doubled ? 2 : 4;
        bool first = !(reported & reason);
        reported |= reason;
        IOLockUnlock(lock);
        if (first)
            IOLog("CuprumGPUAccel: VRAM miss for %llu bytes, display %llu, HiDPI %llu\n", length,
                  normal, doubled);
        return nullptr;
    }
    void giveBack(unsigned slot) {
        IOLockLock(lock);
        busy[slot] = false;
        IOLockUnlock(lock);
    }
    // Stop new loans. Outstanding loans keep the backing wired until free().
    void close() {
        IOLockLock(lock);
        size = 0;
        IOLockUnlock(lock);
    }
    void free() override {
        for (auto *pages : buffers)
            if (pages) {
                pages->complete();
                pages->release();
            }
        if (lock)
            IOLockFree(lock);
        OSObject::free();
    }
};
OSDefineMetaClassAndStructors(CuprumDisplayReserve, OSObject);

void CuprumDisplayLoan::free() {
    auto *pool = reserve;
    unsigned index = slot;
    if (prepared)
        complete();
    IOGeneralMemoryDescriptor::free();
    if (pool) {
        pool->giveBack(index);
        pool->release();
    }
}

class CuprumVidMemory : public IOAccelVidMemory {
    OSDeclareDefaultStructors(CuprumVidMemory);
    NM_TAHOE_FWD(CuprumVidMemory);

  public:
    IOMemoryDescriptor *pages = nullptr;
    CuprumDisplayReserve *reserve = nullptr;
    OSSharedPtr<IOMemoryDescriptor> copyPages() {
        if (reserve)
            IOLockLock(reserve->lock);
        OSSharedPtr<IOMemoryDescriptor> result(pages, OSRetain);
        if (reserve)
            IOLockUnlock(reserve->lock);
        return result;
    }
    bool allocPhysical() override {
        if (copyPages())
            return true;
        const auto length = getLength();
        if (!length || length > 256ULL * 1024 * 1024)
            return false;
        const auto bytes = (length + 4095) & ~4095ULL;
        IOMemoryDescriptor *allocation = allocateVRAM(bytes);
        if (!allocation && reserve) {
            allocation = reserve->take(length, bytes);
            if (allocation)
                IOLog("CuprumGPUAccel: using display reserve for %llu bytes\n", length);
        }
        if (!allocation) {
            static bool reported = false;
            if (!reserve && !__atomic_exchange_n(&reported, true, __ATOMIC_RELAXED))
                IOLog("CuprumGPUAccel: contiguous VRAM unavailable for %llu bytes\n", length);
            return false;
        }
        auto address = allocation->getPhysicalSegment(0, nullptr, kIOMemoryMapperNone);
        if (reserve)
            IOLockLock(reserve->lock);
        if (!pages) {
            pages = allocation;
            *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(this) + 0xc8) = address;
            allocation = nullptr;
        }
        if (reserve)
            IOLockUnlock(reserve->lock);
        releasePages(allocation);
        return true;
    }
    void deallocPhysical() override {
        if (reserve)
            IOLockLock(reserve->lock);
        auto *allocation = pages;
        pages = nullptr;
        *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(this) + 0xc8) = 0;
        if (reserve)
            IOLockUnlock(reserve->lock);
        releasePages(allocation);
    }
    static void releasePages(IOMemoryDescriptor *allocation) {
        if (allocation) {
            // A retained loan must stay wired even after physical detachment.
            if (!OSDynamicCast(CuprumDisplayLoan, allocation))
                allocation->complete();
            allocation->release();
        }
    }
    uint64_t getPhysicalSegment(unsigned long long offset, unsigned long long *size) override {
        IOByteCount contiguous = 0;
        auto memory = copyPages();
        auto address =
            memory ? memory->getPhysicalSegment(offset, &contiguous, kIOMemoryMapperNone) : 0;
        if (size)
            *size = contiguous;
        return address;
    }
    void free() override {
        deallocPhysical();
        OSSafeReleaseNULL(reserve);
        IOAccelVidMemory::free();
    }
};
OSDefineMetaClassAndStructors(CuprumVidMemory, IOAccelVidMemory);

class CuprumResource : public IOAccelResource2 {
    OSDeclareDefaultStructors(CuprumResource);
    NM_TAHOE_FWD(CuprumResource);
    const uint8_t *fields() const { return reinterpret_cast<const uint8_t *>(this); }
    uint64_t level(unsigned face, unsigned lod, int *stride, uint64_t pitch) {
        unsigned base = fields()[kNvResBaseLevel];
        unsigned shift = lod > base ? lod - base : 0;
        if (stride)
            *stride = shift < 64 ? int(pitch >> shift) : 0;
        return face * nvResFaceSize(fields());
    }

  public:
    OSSharedPtr<IOMemoryDescriptor> aperture;
    OSSharedPtr<IOMemoryDescriptor> memory() {
        auto *v = OSDynamicCast(CuprumVidMemory,
                                *reinterpret_cast<OSObject *const *>(fields() + kNvResVidMem));
        return v ? v->copyPages() : nullptr;
    }
    void rebuildPagingBuffer() override {}
    uint64_t getLevelOffset(unsigned char face, unsigned char lod, int *stride) override {
        return level(face, lod, stride, nvResPitch(fields()));
    }
    uint64_t getBackingLevelOffset(unsigned char face, unsigned char lod, int *stride) override {
        return level(face, lod, stride, nvResBackingPitch(fields()));
    }
    uint64_t calculateIOSurfaceDeviceCacheVRAMBytes(unsigned long long *bytes,
                                                    unsigned long long *count) override {
        auto size = nvResFaceSize(fields());
        if (bytes)
            *bytes = size;
        if (count)
            *count = 1;
        return size;
    }
    bool addToAperture() override {
        if (!aperture)
            aperture = memory();
        return aperture != nullptr;
    }
    void removeFromAperture() override { aperture.reset(); }
    void *getApertureMemoryDescriptor(unsigned long long *offset) override {
        if (offset)
            *offset = 0;
        return aperture.get();
    }
    void describe(CuprumPlane &plane) {
        plane.flip.width = *reinterpret_cast<const uint16_t *>(fields() + kNvResWidth);
        plane.flip.height = *reinterpret_cast<const uint16_t *>(fields() + kNvResHeight);
        plane.stride = nvResPitch(fields());
        plane.format = 'BGRA';
    }
};
OSDefineMetaClassAndStructors(CuprumResource, IOAccelResource2);

class CuprumSurface : public IOAccelLegacySurface {
    OSDeclareDefaultStructors(CuprumSurface);
    NM_TAHOE_FWD(CuprumSurface);

  public:
    bool copyFromBuffer(int, int, int, int, unsigned, unsigned, IOAccelEvent *, IOAccelResource2 *,
                        IOAccelSysMemory *, unsigned, unsigned long long, unsigned) override {
        return false;
    }
    bool copyToBuffer(int, int, int, int, unsigned, unsigned, IOAccelEvent *, IOAccelResource2 *,
                      IOAccelSysMemory *, unsigned, unsigned long long, unsigned) override {
        return false;
    }
    void submitSwapCopy(IOAccelEvent *, IOAccelResource2 *, IOAccelResource2 *) override {}
    void shapeSurface(unsigned, unsigned short, unsigned short) override {}
    uint32_t getDirtyBufferBitsFromPrivateModeBits(unsigned long long) override { return 0; }
    void setSyncCommand(unsigned *, unsigned &a, unsigned &b,
                        const _AMDSurfaceSwapSyncOptions &) const override {
        a = b = 0;
    }
    void _pure335() override {}
};
OSDefineMetaClassAndStructors(CuprumSurface, IOAccelLegacySurface);

class CuprumDisplayPipe : public IOAccelLegacyDisplayPipe {
    OSDeclareDefaultStructors(CuprumDisplayPipe);
    NM_TAHOE_FWD(CuprumDisplayPipe);

  public:
    IOGraphicsAccelerator2 *owner = nullptr;
    IOService *display = nullptr;
    bool init(IOGraphicsAccelerator2 *accelerator, IOAccelDisplayMachine *machine,
              IOFramebuffer *framebuffer, unsigned index) override {
        // The family can create this pipe before our publication callback runs.
        owner = accelerator;
        display = framebuffer;
        return IOAccelLegacyDisplayPipe::init(accelerator, machine, framebuffer, index);
    }
    IOAccelMemory *initFramebufferResource(unsigned, IOAccelResource2 *resource) override {
        IOBufferMemoryDescriptor *vram = nullptr;
        if (!owner || !display || !resource ||
            display->callPlatformFunction("cuprum.backing", false, &vram, nullptr, nullptr,
                                          nullptr) ||
            !vram)
            return nullptr;
        auto *wrapped = framebufferMemory(owner, resource, vram);
        vram->release();
        return wrapped;
    }
    IOReturn validateTransaction(IOAccelDisplayPipeTransaction2 *transaction) override {
        return transaction ? kIOReturnSuccess : kIOReturnBadArgument;
    }
    IOReturn performTransaction(IOAccelDisplayPipeTransaction2 *transaction) override {
        if (!transaction || !display)
            return kIOReturnNotReady;
        CuprumPlane plane = {};
        OSSharedPtr<IOMemoryDescriptor> backing;
        plane.flip.transactionAbs = mach_absolute_time();
        if (auto *surface = transaction->getPlaneIOSurface(0, 0)) {
            if (surface->getWidth() > UINT32_MAX || surface->getHeight() > UINT32_MAX ||
                surface->getBytesPerRow() > UINT32_MAX)
                return kIOReturnBadArgument;
            plane.flip.width = surface->getWidth();
            plane.flip.height = surface->getHeight();
            plane.flip.surface = surface->getSurfaceID();
            plane.stride = surface->getBytesPerRow();
            plane.format = surface->getPixelFormat();
            plane.memory = surface->getMemoryDescriptor();
        } else if (auto *resource =
                       OSDynamicCast(CuprumResource, transaction->getPlaneResource(0, 0))) {
            resource->describe(plane);
            backing = resource->memory();
            plane.memory = backing.get();
        } else
            return kIOReturnSuccess;
        return display->callPlatformFunction("cuprum.present", false, &plane, nullptr, nullptr,
                                             nullptr);
    }
    bool isTransactionComplete(IOAccelDisplayPipeTransaction2 *) override { return true; }
};
OSDefineMetaClassAndStructors(CuprumDisplayPipe, IOAccelLegacyDisplayPipe);

class CuprumGLContext : public IOAccelGLContext2 {
    OSDeclareDefaultStructors(CuprumGLContext);
    NM_TAHOE_FWD(CuprumGLContext);
    void _pure362() override {}
    void _pure363() override {}
    void _pure364() override {}
    void _pure367() override {}
};
OSDefineMetaClassAndStructors(CuprumGLContext, IOAccelGLContext2);

class Cuprum2DContext : public IOAccel2DContext2 {
    OSDeclareDefaultStructors(Cuprum2DContext);
    NM_TAHOE_FWD(Cuprum2DContext);
    void _pure362() override {}
    void _pure363() override {}
};
OSDefineMetaClassAndStructors(Cuprum2DContext, IOAccel2DContext2);

class CuprumCLContext : public IOAccelCLContext2 {
    OSDeclareDefaultStructors(CuprumCLContext);
    NM_TAHOE_FWD(CuprumCLContext);
};
OSDefineMetaClassAndStructors(CuprumCLContext, IOAccelCLContext2);

class CuprumVideoContext : public IOAccelVideoContext2 {
    OSDeclareDefaultStructors(CuprumVideoContext);
    NM_TAHOE_FWD(CuprumVideoContext);
};
OSDefineMetaClassAndStructors(CuprumVideoContext, IOAccelVideoContext2);

class CuprumGPUAccel : public IOGraphicsAccelerator2 {
    OSDeclareDefaultStructors(CuprumGPUAccel);
    NM_TAHOE_FWD(CuprumGPUAccel);
    IOBufferMemoryDescriptor *stampPage = nullptr;
    CuprumDisplayReserve *reserve = nullptr;
    IORangeAllocator *ranges[32] = {};
    IOAccelCuprumCarrier *carriers[16] = {};
    unsigned carrierCount = 0, nextCarrier = 0;
    CuprumDisplayMachine *machine = nullptr;
    IOFramebuffer *display = nullptr;
    IOService *transport = nullptr, *control = nullptr;
    IONotifier *observer = nullptr;
    IOWorkLoop *loop = nullptr;
    IOTimerEventSource *timeout = nullptr, *activate = nullptr;
    IOLock *state = nullptr;
    bool holding = false, armed = false, withdrawn = false;
    int servers[2][2] = {};
    static bool published(void *, void *, IOService *, IONotifier *);
    static void registerDisplay(OSObject *, IOTimerEventSource *);
    static void endHold(OSObject *, IOTimerEventSource *);
    void withdraw(const char *);
    void tearDown();

  public:
    bool start(IOService *) override;
    void stop(IOService *) override;
    void free() override;
    IOReturn newUserClient(task_t, void *, UInt32, IOUserClient **) override;
    IOReturn setProperties(OSObject *) override;
    bool configureDevice(IOPCIDevice *device) override { return device != nullptr; }
    void teardownDevice(IOPCIDevice *) override {}
    void populateAccelConfig(IOAccelConfig *) override;
    uint64_t getStampMemory(unsigned *count) override {
        if (count)
            *count = stampPage ? 4096 : 0;
        return reinterpret_cast<uint64_t>(stampPage);
    }
    OSObject *createKernelGPUTask() override { return createUserGPUTask(); }
    OSObject *createUserGPUTask() override {
        auto *task = OSTypeAlloc(CuprumTask);
        if (task && !task->init(this, 1, ranges))
            OSSafeReleaseNULL(task);
        return task;
    }
    OSObject *newEventMachine() override {
        auto *events = OSTypeAlloc(CuprumEventMachine);
        if (events && stampPage)
            events->stamps = static_cast<unsigned *>(stampPage->getBytesNoCopy());
        return events;
    }
    OSObject *newDisplayMachine() override {
        machine = OSTypeAlloc(CuprumDisplayMachine);
        if (machine)
            machine->owner = this;
        return machine;
    }
    OSObject *newDisplayPipe() override { return OSTypeAlloc(CuprumDisplayPipe); }
    OSObject *newGLContext() override { return OSTypeAlloc(CuprumGLContext); }
    OSObject *newCLContext() override { return OSTypeAlloc(CuprumCLContext); }
    OSObject *newSurface() override { return OSTypeAlloc(CuprumSurface); }
    OSObject *new2DContext() override { return OSTypeAlloc(Cuprum2DContext); }
    OSObject *newVideoContext() override { return OSTypeAlloc(CuprumVideoContext); }
    OSObject *newSysMemory() override { return OSTypeAlloc(CuprumSysMemory); }
    OSObject *newVidMemory() override {
        auto *memory = OSTypeAlloc(CuprumVidMemory);
        if (memory && reserve) {
            reserve->retain();
            memory->reserve = reserve;
        }
        return memory;
    }
    OSObject *newResource() override { return OSTypeAlloc(CuprumResource); }
    OSObject *newMemoryMap() override { return OSTypeAlloc(CuprumMemoryMap); }
};
OSDefineMetaClassAndStructors(CuprumGPUAccel, IOGraphicsAccelerator2);
NM_TAHOE_FWD_DEFS

void CuprumGPUAccel::populateAccelConfig(IOAccelConfig *config) {
    // Leave the family-owned words in the config block intact.
    if (!config)
        return;
    auto *words = reinterpret_cast<uint32_t *>(config);
    const char *name = "CuprumGPUAccel";
    memcpy(words, &name, sizeof(name));
    words[2] = 0x30844300;
    words[3] = 15;
    words[6] = 8;
    words[10] = 1;
    words[12] = 0x40004000;
    words[13] = words[14] = 32768;
    words[17] = (words[17] & 0xff00) | 0x01010000;
    const uint32_t limits[] = {15, 31, 31, 0x7fffffff, 0, 12};
    memcpy(words + 18, limits, sizeof(limits));
    words[25] = 0x4b;
}

bool CuprumGPUAccel::start(IOService *provider) {
    int off = 0;
    if (PE_parse_boot_argn("cuprumoff", &off, sizeof(off)) && off)
        return false;
    state = IOLockAlloc();
    if (!state)
        return false;
    stampPage = IOBufferMemoryDescriptor::inTaskWithOptions(
        kernel_task, kIODirectionInOut | kIOMemoryPhysicallyContiguous, 16384, 4096);
    if (!stampPage)
        return false;
    if (stampPage->prepare()) {
        OSSafeReleaseNULL(stampPage);
        return false;
    }
    bzero(stampPage->getBytesNoCopy(), 16384);
#if NM_ERA >= 1100
    reserve = OSTypeAlloc(CuprumDisplayReserve);
    if (reserve && !reserve->init())
        OSSafeReleaseNULL(reserve);
#endif
    for (auto &allocator : ranges) {
        allocator = IORangeAllocator::withRange(1ULL << 40, 4096);
        if (!allocator || !allocator->allocateRange(0, 1 << 20))
            return false;
    }
    if (!IOGraphicsAccelerator2::start(provider))
        return false;
    setProperty("IOAccelRevision", 2ULL, 32);
    setProperty("IOVARendererID", 0x01020000ULL, 32);
    setProperty("IOAccelIndex", 0ULL, 32);
    setProperty("CuprumGPUWindowServer", kOSBooleanFalse);
    setProperty("CuprumGPUArmState", "Waiting for display");
    for (auto &entry : carriers) {
        entry = OSTypeAlloc(IOAccelCuprumCarrier);
        if (!entry || !entry->init() || !entry->attach(this)) {
            OSSafeReleaseNULL(entry);
            break;
        }
        ++carrierCount;
    }
    loop = IOWorkLoop::workLoop();
    activate = IOTimerEventSource::timerEventSource(this, registerDisplay);
    timeout = IOTimerEventSource::timerEventSource(this, endHold);
    if (!machine || !carrierCount || !loop || !activate || !timeout ||
        loop->addEventSource(activate) || loop->addEventSource(timeout)) {
        tearDown();
        return false;
    }
    registerService();
    adjustBusy(1);
    holding = true;
    timeout->setTimeoutMS(20000);
    OSDictionary *match = serviceMatching("CuprumGPUFramebuffer");
    if (match) {
        observer = addMatchingNotification(gIOFirstPublishNotification, match, published, this,
                                           nullptr, 0);
        match->release();
    }
    if (!observer) {
        tearDown();
        return false;
    }
    return true;
}

bool CuprumGPUAccel::published(void *context, void *, IOService *service, IONotifier *) {
    auto *accel = static_cast<CuprumGPUAccel *>(context);
    auto *fb = OSDynamicCast(IOFramebuffer, service);
    auto *nub = fb ? fb->getProvider() : nullptr;
    auto *gpu = nub ? nub->getProvider() : nullptr;
    if (!gpu || !gpu->metaCast(kVGUCServiceClass) || gpu->getProvider() != accel->getProvider())
        return true;
    IOLockLock(accel->state);
    if (!accel->display && !accel->withdrawn) {
        fb->retain();
        gpu->retain();
        accel->display = fb;
        accel->transport = gpu;
        for (unsigned i = 0; i < accel->carrierCount; ++i) {
            fb->retain();
            accel->carriers[i]->display = fb;
        }
        accel->activate->setTimeoutMS(1);
    }
    IOLockUnlock(accel->state);
    return true;
}

void CuprumGPUAccel::endHold(OSObject *owner, IOTimerEventSource *) {
    auto *accel = static_cast<CuprumGPUAccel *>(owner);
    IOLockLock(accel->state);
    bool held = accel->holding;
    accel->holding = false;
    IOLockUnlock(accel->state);
    if (held)
        accel->adjustBusy(-1);
}

void CuprumGPUAccel::registerDisplay(OSObject *owner, IOTimerEventSource *) {
    auto *accel = static_cast<CuprumGPUAccel *>(owner);
    auto *fb = accel->display;
    char path[512];
    int length = sizeof(path);
    auto *caps = OSDictionary::withCapacity(2);
    if (caps && accel->getPath(path, &length, gIOServicePlane)) {
        fb->setProperty("IOAccelTypes", path);
        fb->setProperty("IOAccelIndex", 0ULL, 32);
        if (!accel->machine->getFramebufferCount())
            accel->machine->found_framebuffer(fb);
        if (accel->machine->getFramebufferCount() == 1) {
            // Initialise scanout resources before advertising Metal to WindowServer.
            if (accel->reserve)
                accel->reserve->fill(fb);
            accel->machine->display_mode_will_change(0);
            accel->machine->display_mode_did_change(0);
            accel->control = startDeviceControl(accel->getProvider(), fb);
            caps->setObject("DisplayPipeSupported", kOSBooleanTrue);
            caps->setObject("TransactionsSupported", kOSBooleanTrue);
            IOLockLock(accel->state);
            if (!accel->withdrawn && !static_cast<IOService *>(fb)->callPlatformFunction(
                                         "cuprum.pipe", false, accel, nullptr, nullptr, nullptr)) {
                accel->setProperty("IOAccelDisplayPipeCapabilities", caps);
                accel->setProperty("MetalPluginClassName", "CuprumMTLDevice");
                accel->setProperty("MetalPluginName", "CuprumMetal");
                accel->setProperty("IOGLBundleName", "AppleMetalOpenGLRenderer");
                accel->setProperty("CuprumGPUWindowServer", kOSBooleanTrue);
                accel->setProperty("CuprumGPUArmState", "Display and Metal");
                accel->armed = true;
            }
            IOLockUnlock(accel->state);
        } else
            accel->setProperty("CuprumGPUArmState", "Display unavailable");
    }
    OSSafeReleaseNULL(caps);
    endHold(owner, nullptr);
}

void CuprumGPUAccel::withdraw(const char *reason) {
    if (withdrawn)
        return;
    armed = false;
    withdrawn = true;
    removeProperty("MetalPluginName");
    removeProperty("MetalPluginClassName");
    removeProperty("IOGLBundleName");
    removeProperty("IOAccelDisplayPipeCapabilities");
    setProperty("CuprumGPUWindowServer", kOSBooleanFalse);
    setProperty("CuprumGPUGuard", reason);
    setProperty("CuprumGPUArmState", "Software compositor");
    if (display)
        static_cast<IOService *>(display)->callPlatformFunction("cuprum.pipe", false, nullptr,
                                                                nullptr, nullptr, nullptr);
}

IOReturn CuprumGPUAccel::newUserClient(task_t owner, void *security, UInt32 type,
                                       IOUserClient **out) {
    if (!out)
        return kIOReturnBadArgument;
    char name[32] = {};
    proc_selfname(name, sizeof(name));
    uid_t uid = kauth_cred_getuid(kauth_cred_get());
    bool windowServer = (uid == 88 || uid == 0) && !strcmp(name, "WindowServer");
    IOLockLock(state);
    bool reject = windowServer &&
                  ((armed && type == 0) || (withdrawn && (type == kVGUCAccelType || type == 4)));
    IOService *carrier = nullptr, *gpu = nullptr;
    if (!reject && type == kVGUCAccelType && transport && carrierCount) {
        carrier = carriers[nextCarrier++ % carrierCount];
        gpu = transport;
        carrier->retain();
        gpu->retain();
    }
    IOLockUnlock(state);
    if (reject)
        return kIOReturnUnsupported;
    if (type == kVGUCAccelType) {
        if (!gpu)
            return kIOReturnNotReady;
        IOUserClient *client = nullptr;
        IOReturn rc =
            gpu->callPlatformFunction("cuprum.newClient", false, owner, &client, nullptr, nullptr);
        gpu->release();
        if (!rc) {
            if (!client || !client->attach(carrier))
                rc = kIOReturnNotAttached;
            else if (!client->start(carrier)) {
                client->detach(carrier);
                rc = kIOReturnError;
            }
        }
        carrier->release();
        if (rc) {
            OSSafeReleaseNULL(client);
            return rc;
        }
        *out = client;
    } else {
        IOReturn rc = IOGraphicsAccelerator2::newUserClient(owner, security, type, out);
        if (windowServer && type == 4)
            setProperty("CuprumGPUPipeOpenResult", static_cast<uint32_t>(rc), 32);
        if (rc)
            return rc;
    }
    if (windowServer && (type == 4 || type == kVGUCAccelType)) {
        int pid = proc_selfpid();
        IOLockLock(state);
        auto &seen = servers[type == 4];
        if (armed && pid != seen[0] && pid != seen[1]) {
            if (!seen[0])
                seen[0] = pid;
            else if (!seen[1])
                seen[1] = pid;
            else
                withdraw("Third WindowServer process");
        }
        IOLockUnlock(state);
    }
    return kIOReturnSuccess;
}

IOReturn CuprumGPUAccel::setProperties(OSObject *object) {
    auto *dict = OSDynamicCast(OSDictionary, object);
    if (!dict)
        return kIOReturnBadArgument;
    auto *selection = OSDynamicCast(OSString, dict->getObject("MetalPluginName"));
    auto *ws = dict->getObject("CuprumGPUWindowServer");
    if (dict->getObject("MetalPluginClassName") ||
        (dict->getObject("MetalPluginName") && !selection))
        return kIOReturnBadArgument;
    if (!selection && !ws)
        return IOGraphicsAccelerator2::setProperties(object);
    if (IOUserClient::clientHasPrivilege(current_task(), kIOClientPrivilegeAdministrator))
        return kIOReturnNotPrivileged;
    IOLockLock(state);
    IOReturn rc = kIOReturnBadArgument;
    if (ws == kOSBooleanFalse) {
        withdraw("Administrator request");
        rc = kIOReturnSuccess;
    } else if (!armed || withdrawn)
        rc = kIOReturnNotReady;
    else if (selection &&
             (selection->isEqualTo("CuprumMetalSystem") || selection->isEqualTo("CuprumMetal"))) {
        rc = setProperty("MetalPluginName", selection) ? kIOReturnSuccess : kIOReturnNoMemory;
    }
    IOLockUnlock(state);
    return rc;
}

void CuprumGPUAccel::tearDown() {
    if (observer) {
        observer->remove();
        observer = nullptr;
    }
    if (loop && activate) {
        activate->cancelTimeout();
        loop->removeEventSource(activate);
    }
    if (loop && timeout) {
        timeout->cancelTimeout();
        loop->removeEventSource(timeout);
    }
    endHold(this, nullptr);
    OSSafeReleaseNULL(activate);
    OSSafeReleaseNULL(timeout);
    OSSafeReleaseNULL(loop);
    if (reserve)
        reserve->close();
    IOLockLock(state);
    withdraw("Stopped");
    carrierCount = 0;
    IOLockUnlock(state);
    for (auto &entry : carriers) {
        if (entry)
            entry->detach(this);
        OSSafeReleaseNULL(entry);
    }
    if (control)
        control->terminate();
    OSSafeReleaseNULL(control);
}
void CuprumGPUAccel::stop(IOService *provider) {
    tearDown();
    IOGraphicsAccelerator2::stop(provider);
}
void CuprumGPUAccel::free() {
    OSSafeReleaseNULL(reserve);
    if (stampPage)
        stampPage->complete();
    OSSafeReleaseNULL(stampPage);
    for (auto &range : ranges)
        OSSafeReleaseNULL(range);
    OSSafeReleaseNULL(transport);
    OSSafeReleaseNULL(display);
    if (state)
        IOLockFree(state);
    IOGraphicsAccelerator2::free();
}
