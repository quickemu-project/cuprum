// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include <IOKit/IOBufferMemoryDescriptor.h>
#include <IOKit/IOService.h>
#include <IOKit/IOLocks.h>
#include <IOKit/IOUserClient.h>
#include "Surfaces.hpp"

class CuprumClient;
class IORangeAllocator;
class IOPCIDevice;
class IOFilterInterruptEventSource;
class IOInterruptEventSource;
class IOTimerEventSource;
struct CuprumQueue;

class CuprumGPU : public IOService {
  OSDeclareDefaultStructors(CuprumGPU) public : IOService *probe(IOService *, SInt32 *) override;
    bool start(IOService *) override;
    void stop(IOService *) override;
    void free() override;
    IOReturn callPlatformFunction(const OSSymbol *, bool, void *, void *, void *, void *) override;
    IOReturn newUserClient(task_t, void *, UInt32, OSDictionary *, IOUserClient **) override;
    IOReturn makeClient(task_t, IOUserClient **);
    CuprumSurfaces surfaces;

    uint32_t pciVendor() const { return 0x1af4; }
    uint32_t pciDevice() const { return 0x1050; }
    uint64_t features() const { return __atomic_load_n(&negotiated, __ATOMIC_ACQUIRE); }
    uint32_t capsetCount() const { return count; }
    bool capsetInfo(uint32_t index, uint32_t *id, uint32_t *version, uint32_t *size);
    bool getCapset(uint32_t id, uint32_t version, void *dest, uint32_t size);
    uint64_t hostmemSize() const { return windowSize; }
    uint64_t hostmemDescriptorOffset() const { return windowOffset; }
    IOMemoryDescriptor *hostmemDescriptor() const { return window; }
    bool hostmemAllocate(uint64_t size, uint64_t *offset);
    void hostmemFree(uint64_t offset, uint64_t size);

    uint32_t allocateResourceID() {
        return __atomic_add_fetch(&resourceCounter, 1, __ATOMIC_RELAXED);
    }
    uint32_t allocateContextID() {
        return __atomic_add_fetch(&contextCounter, 1, __ATOMIC_RELAXED);
    }
    uint64_t allocateFenceID() { return __atomic_add_fetch(&fenceCounter, 1, __ATOMIC_RELAXED); }
    bool createContext(uint32_t ctx);
    bool destroyContext(uint32_t ctx);
    bool attach(uint32_t ctx, uint32_t resource, bool enable);
    bool createBlob(uint32_t ctx, uint32_t resource, uint32_t mem, uint32_t flags, uint64_t id,
                    uint64_t size, IOBufferMemoryDescriptor *guest);
    bool mapBlob(uint32_t resource, uint64_t offset, uint32_t *mapInfo);
    bool unmapBlob(uint32_t resource);
    bool unref(uint32_t resource);
    bool submit3D(uint32_t ctx, uint32_t ring, uint64_t fence, const void *cs, uint32_t bytes,
                  CuprumClient *owner, bool fenced = true);

    uint32_t scanoutBlob() const { return __atomic_load_n(&currentBlob, __ATOMIC_ACQUIRE); }
    bool setScanoutBlob(uint32_t resource, uint32_t width, uint32_t height, uint32_t stride,
                        uint32_t offset, uint32_t format = 2, uint64_t transactionAbs = 0);
    bool restoreScanout();

  private:
    IOPCIDevice *pci = nullptr;
    IOWorkLoop *loop = nullptr;
    IOFilterInterruptEventSource *interrupt = nullptr;
    IOTimerEventSource *timer = nullptr;
    IOMemoryMap *bars[6] = {};
    volatile uint8_t *common = nullptr, *notify = nullptr, *isr = nullptr;
    volatile uint32_t *config = nullptr;
    uint32_t notifyStride = 0, notifyLength = 0;
    bool msi = false, online = false, surfacesReady = false;
    IOLock *queueLock = nullptr, *displayLock = nullptr;
    CuprumQueue *queues = nullptr;
    uint64_t negotiated = 0, fenceCounter = 0;
    uint32_t resourceCounter = 0, contextCounter = 0, count = 0;
    struct {
        uint32_t id, version, size, reserved;
    } caps[8] = {};
    IOMemoryDescriptor *window = nullptr;
    uint64_t windowOffset = 0, windowSize = 0;
    IORangeAllocator *ranges = nullptr;

    bool discover();
    bool initialise();
    bool venusProbe();
    bool filter(IOFilterInterruptEventSource *);
    void service(IOInterruptEventSource *, int);
    void poll(IOTimerEventSource *);
    void drain();
    void reset();
    void shutdown();
    bool send(const void *request, uint32_t length, void *reply = nullptr, uint32_t replySize = 0,
              uint32_t expected = 0x1100, const void *payload = nullptr, uint32_t payloadSize = 0,
              CuprumClient *owner = nullptr);
    bool backing(uint32_t resource, IOBufferMemoryDescriptor *memory, uint64_t size,
                 void *blob = nullptr);

    OSData *edid = nullptr;
    uint32_t preferredWidth = 0, preferredHeight = 0;
    IOBufferMemoryDescriptor *screen = nullptr, *cursor = nullptr;
    uint32_t screenID = 0, screenWidth = 0, screenHeight = 0, pitch = 0, currentBlob = 0;
    uint64_t modeset = 0;
    uint32_t cursorID = 0, hotX = 0, hotY = 0, cursorX = 0, cursorY = 0;
    bool visible = false;
    void queryDisplay();
    bool image(IOBufferMemoryDescriptor *memory, uint32_t width, uint32_t height, uint32_t format,
               uint32_t *resource);
    bool scanout(IOBufferMemoryDescriptor *memory, uint32_t width, uint32_t height,
                 uint32_t stride);
    bool flush(uint32_t x, uint32_t y, uint32_t width, uint32_t height);
    bool cursorAction(bool update);
};
