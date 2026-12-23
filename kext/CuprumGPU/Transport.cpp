// SPDX-License-Identifier: GPL-3.0-only
#include "CuprumGPU.hpp"
#include "Wire.hpp"
#include "Client.hpp"
#include <IOKit/IODeviceMemory.h>
#include <IOKit/IOFilterInterruptEventSource.h>
#include <IOKit/IORangeAllocator.h>
#include <IOKit/IOTimerEventSource.h>
#include <IOKit/IOWorkLoop.h>
#include <IOKit/pci/IOPCIDevice.h>
#include <kern/clock.h>
#include <mach/mach_time.h>

using namespace wire;

namespace {
constexpr unsigned depth = 128;
struct Descriptor {
    uint64_t address;
    uint32_t length;
    uint16_t flags, next;
};
struct CommonConfig {
    uint32_t deviceSelector, deviceFeatures, driverSelector, driverFeatures;
    uint16_t configVector, queueCount;
    uint8_t status, generation;
    uint16_t selectQueue, size, queueVector, enable, notifyOffset;
    struct {
        uint32_t low, high;
    } descriptors, available, used;
};
static_assert(sizeof(CommonConfig) == 56, "virtio PCI common configuration");
struct SplitRing {
    Descriptor descriptors[depth];
    struct {
        uint16_t flags, index, heads[depth];
    } available;
    struct {
        uint16_t flags, index;
        struct {
            uint32_t head, bytes;
        } entries[depth];
    } used;
};
static_assert(sizeof(SplitRing) <= 4096, "split ring must fit in a page");

struct Pending {
    IOBufferMemoryDescriptor *buffer;
    CuprumClient *owner;
    Header *reply;
    uint64_t fence, deadline;
    uint32_t context, expected, capacity;
    bool fenced, done, ok;
};

IOBufferMemoryDescriptor *dma(uint32_t bytes, uint64_t &address) {
    auto memory = IOBufferMemoryDescriptor::withOptions(
        kIODirectionInOut | kIOMemoryPhysicallyContiguous | kIOMemoryMapperNone, bytes, 4096);
    if (!memory)
        return nullptr;
    IOByteCount span = 0;
    address = memory->getPhysicalSegment(0, &span, kIOMemoryMapperNone);
    if (!address || span < bytes) {
        memory->release();
        return nullptr;
    }
    bzero(memory->getBytesNoCopy(), bytes);
    return memory;
}

uint64_t afterMS(uint32_t ms) {
    uint64_t deadline;
    clock_interval_to_deadline(ms, kMillisecondScale, &deadline);
    return deadline;
}
} // namespace

struct CuprumQueue {
    IOBufferMemoryDescriptor *buffer;
    SplitRing *ring;
    volatile uint16_t *doorbell;
    uint16_t size, produced, consumed;
    Pending work[depth / 2];
};

bool CuprumGPU::discover() {
    // The shared-memory capability describes a window within a 64-bit BAR.
    // Match by address rather than relying on the descriptor's concrete class.
    uint8_t cap = pci->configRead8(0x34);
    for (unsigned i = 0; i < 48 && cap >= 0x40 && cap <= 0xfc && !(cap & 3);
         ++i, cap = pci->configRead8(cap + 1)) {
        if (pci->configRead8(cap) != 9)
            continue;
        uint8_t length = pci->configRead8(cap + 2), kind = pci->configRead8(cap + 3);
        if (cap + length > 256 || length < 16 || !(kind == 8 || (kind >= 1 && kind <= 4)))
            continue;
        uint8_t bar = pci->configRead8(cap + 4);
        if (bar >= 6)
            continue;
        uint8_t reg = kIOPCIConfigBaseAddress0 + 4 * bar;
        uint64_t offset = pci->configRead32(cap + 8), size = pci->configRead32(cap + 12);
        if (kind == 8) {
            if (length < 24 || bar == 5 || pci->configRead8(cap + 5) != 1 || window)
                continue;
            offset |= uint64_t(pci->configRead32(cap + 16)) << 32;
            size |= uint64_t(pci->configRead32(cap + 20)) << 32;
            uint32_t low = pci->configRead32(reg);
            if ((low & 7) != 4 || !size || ((size | offset) & 4095))
                continue;
            uint64_t base = (uint64_t(pci->configRead32(reg + 4)) << 32) | (low & ~15u);
            if (!base || offset > UINT64_MAX - base || size > UINT64_MAX - base - offset)
                continue;
            for (unsigned n = 0; n < pci->getDeviceMemoryCount(); ++n) {
                auto md = reinterpret_cast<IOMemoryDescriptor *>(pci->getDeviceMemoryWithIndex(n));
                if (!md || md->getPhysicalSegment(0, nullptr, kIOMemoryMapperNone) != base)
                    continue;
                if (offset > md->getLength() || size > md->getLength() - offset)
                    return false;
                window = md;
                window->retain();
                windowOffset = offset;
                break;
            }
            // Ventura can list only the high dword of BAR4 as an I/O port. QEMU
            // dedicates the whole 64-bit, prefetchable BAR to the host-visible window.
            if (!window && bar == 4 && (low & 8) && !offset && !(size & (size - 1)) &&
                !(base & (size - 1)))
                window = IODeviceMemory::withRange(base, size);
            windowSize = size;
            continue;
        }
        if (!bars[bar])
            bars[bar] = pci->mapDeviceMemoryWithRegister(reg);
        auto mapping = bars[bar];
        if (!mapping || offset + size > mapping->getLength())
            return false;
        auto address = reinterpret_cast<volatile uint8_t *>(mapping->getVirtualAddress() + offset);
        if (kind == 1 && size >= 56)
            common = address;
        if (kind == 2 && size >= 2 && length >= 20) {
            notify = address;
            notifyStride = pci->configRead32(cap + 16);
            notifyLength = size;
        }
        if (kind == 3 && size)
            isr = address;
        if (kind == 4 && size >= 16)
            config = reinterpret_cast<volatile uint32_t *>(address);
    }
    return common && notify && isr && config && window;
}

bool CuprumGPU::initialise() {
    ranges = IORangeAllocator::withRange(windowSize - 1, 4096, 256, IORangeAllocator::kLocking);
    queues = static_cast<CuprumQueue *>(IOMallocZero(sizeof(CuprumQueue) * 2));
    loop = IOWorkLoop::workLoop();
    if (!ranges || !queues || !loop)
        return false;
    int interruptIndex = 0;
    for (int i = 0; i < 64; ++i) {
        int type;
        if (pci->getInterruptType(i, &type) != kIOReturnSuccess)
            break;
        if (type & kIOInterruptTypePCIMessaged) {
            interruptIndex = i;
            msi = true;
            break;
        }
    }
    interrupt = IOFilterInterruptEventSource::filterInterruptEventSource(
        this, OSMemberFunctionCast(IOInterruptEventSource::Action, this, &CuprumGPU::service),
        OSMemberFunctionCast(IOFilterInterruptEventSource::Filter, this, &CuprumGPU::filter), pci,
        interruptIndex);
    timer = IOTimerEventSource::timerEventSource(
        this, OSMemberFunctionCast(IOTimerEventSource::Action, this, &CuprumGPU::poll));
    if (!interrupt || !timer || loop->addEventSource(interrupt) != kIOReturnSuccess ||
        loop->addEventSource(timer) != kIOReturnSuccess)
        return false;

    auto &regs = *reinterpret_cast<volatile CommonConfig *>(common);
    volatile uint8_t &status = regs.status;
    status = 0;
    for (unsigned i = 0; status && i < 100; ++i)
        IOSleep(1);
    if (status)
        return false;
    status = 1;
    status = 3;
    regs.deviceSelector = 0;
    uint64_t offered = regs.deviceFeatures;
    regs.deviceSelector = 1;
    offered |= uint64_t(regs.deviceFeatures) << 32;
    // VERSION_1, VIRGL, RESOURCE_BLOB and CONTEXT_INIT. EDID is optional.
    constexpr uint64_t required = (1ULL << 32) | 0x19;
    if ((offered & required) != required || regs.queueCount < 2)
        return false;
    negotiated = offered & (required | 2);
    regs.driverSelector = 0;
    regs.driverFeatures = uint32_t(negotiated);
    regs.driverSelector = 1;
    regs.driverFeatures = 1;
    status = 11;
    if (!(status & 8))
        return false;

    interrupt->enable();
    if (msi) {
        regs.configVector = 0;
        if (regs.configVector != 0)
            return false;
    }
    for (unsigned i = 0; i < 2; ++i) {
        CuprumQueue &q = queues[i];
        regs.selectQueue = i;
        uint16_t maximum = regs.size;
        if (maximum < 2 || regs.enable)
            return false;
        q.size = depth;
        while (q.size > maximum)
            q.size >>= 1;
        uint64_t physical;
        q.buffer = dma(4096, physical);
        if (!q.buffer)
            return false;
        q.ring = static_cast<SplitRing *>(q.buffer->getBytesNoCopy());
        uint64_t doorOffset = uint64_t(regs.notifyOffset) * notifyStride;
        if (doorOffset + 2 > notifyLength)
            return false;
        q.doorbell = reinterpret_cast<volatile uint16_t *>(notify + doorOffset);
        regs.size = q.size;
        regs.queueVector = msi ? 0 : 0xffff;
        if (msi && regs.queueVector != 0)
            return false;
        auto setAddress = [](auto &reg, uint64_t address) {
            reg.low = uint32_t(address);
            reg.high = uint32_t(address >> 32);
        };
        setAddress(regs.descriptors, physical);
        setAddress(regs.available, physical + __builtin_offsetof(SplitRing, available));
        setAddress(regs.used, physical + __builtin_offsetof(SplitRing, used));
        regs.enable = 1;
    }
    IOLockLock(queueLock);
    status = 15;
    online = true;
    count = config[3];
    if (count > 8)
        count = 8;
    IOLockUnlock(queueLock);
    timer->setTimeoutMS(25);
    return true;
}

bool CuprumGPU::filter(IOFilterInterruptEventSource *) { return msi || (*isr & 3); }

void CuprumGPU::service(IOInterruptEventSource *, int) {
    IOLockLock(queueLock);
    if (online)
        drain();
    IOLockUnlock(queueLock);
}

void CuprumGPU::poll(IOTimerEventSource *) {
    IOLockLock(queueLock);
    if (online) {
        drain();
        uint64_t now = mach_absolute_time();
        for (auto &job : queues[0].work) {
            if (job.owner && now >= job.deadline) {
                IOLog("CuprumGPU: fence timeout, resetting device\n");
                reset();
                break;
            }
        }
        if (online)
            timer->setTimeoutMS(25);
    }
    IOLockUnlock(queueLock);
}

void CuprumGPU::drain() {
    if (common[20] & 0x40) {
        reset();
        return;
    }
    for (unsigned i = 0; i < 2; ++i) {
        auto &q = queues[i];
        auto &used = q.ring->used;
        while (q.consumed != __atomic_load_n(&used.index, __ATOMIC_ACQUIRE)) {
            auto entry = used.entries[q.consumed++ % q.size];
            if (entry.head >= q.size || (entry.head & 1)) {
                reset();
                return;
            }
            Pending &job = q.work[entry.head / 2];
            if (!job.buffer || job.done) {
                reset();
                return;
            }
            // QEMU echoes the context and fence, but not the ring index.
            job.ok = i == 1 ||
                     (entry.bytes == job.capacity && job.reply->opcode == job.expected &&
                      (!job.fenced || ((job.reply->flags & 1) && job.reply->fence == job.fence &&
                                       job.reply->context == job.context)));
            job.done = true;
            if (job.owner) {
                job.owner->fenceSignaled(job.fence, job.ok);
                job.buffer->release();
                job = {};
            }
            IOLockWakeup(queueLock, queues, false);
        }
    }
}

bool CuprumGPU::send(const void *request, uint32_t length, void *reply, uint32_t replySize,
                     uint32_t expected, const void *payload, uint32_t payloadSize,
                     CuprumClient *owner) {
    const auto &header = *static_cast<const Header *>(request);
    unsigned index = header.opcode >= 0x300;
    uint32_t responseOffset = (length + payloadSize + 7) & ~7u;
    uint32_t capacity = index ? 0 : sizeof(Header) + replySize;
    uint64_t address;
    auto memory = dma(responseOffset + capacity, address);
    if (!memory)
        return false;
    auto bytes = static_cast<uint8_t *>(memory->getBytesNoCopy());
    memcpy(bytes, request, length);
    if (payloadSize)
        memcpy(bytes + length, payload, payloadSize);
    auto response = reinterpret_cast<Header *>(bytes + responseOffset);
    uint64_t deadline = afterMS(10000);
    IOLockLock(queueLock);
    while (online && mach_absolute_time() < deadline) {
        drain();
        if (!online)
            break;
        auto &q = queues[index];
        uint16_t head = 0;
        while (head < q.size && q.work[head / 2].buffer)
            head += 2;
        if (head == q.size) {
            IOLockSleepDeadline(queueLock, queues, afterMS(5), THREAD_UNINT);
            continue;
        }
        auto &job = q.work[head / 2];
        job = {memory,         owner,    response, header.fence,           afterMS(60000),
               header.context, expected, capacity, bool(header.flags & 1), false,
               false};
        auto &ring = *q.ring;
        ring.descriptors[head] = {address, length + payloadSize, uint16_t(!index),
                                  uint16_t(head + 1)};
        if (!index)
            ring.descriptors[head + 1] = {address + responseOffset, capacity, 2, 0};
        ring.available.heads[q.produced % q.size] = head;
        __atomic_store_n(&ring.available.index, ++q.produced, __ATOMIC_RELEASE);
        __atomic_thread_fence(__ATOMIC_SEQ_CST);
        *q.doorbell = index;
        if (owner) {
            IOLockUnlock(queueLock);
            return true;
        }
        while (!job.done && online && mach_absolute_time() < deadline) {
            drain();
            if (!job.done && online)
                IOLockSleepDeadline(queueLock, queues, afterMS(5), THREAD_UNINT);
        }
        if (!job.done && online)
            reset();
        bool ok = job.done && job.ok;
        if (ok && replySize)
            memcpy(reply, response + 1, replySize);
        job = {};
        IOLockWakeup(queueLock, queues, false);
        IOLockUnlock(queueLock);
        memory->release();
        return ok;
    }
    IOLockUnlock(queueLock);
    memory->release();
    return false;
}

void CuprumGPU::reset() {
    online = false;
    __atomic_store_n(&negotiated, 0, __ATOMIC_RELEASE);
    if (common) {
        common[20] = 0;
        for (unsigned i = 0; common[20] && i < 100; ++i)
            IOSleep(1);
    }
    pci->setBusMasterEnable(false);
    if (!queues)
        return;
    for (unsigned i = 0; i < 2; ++i) {
        for (auto &job : queues[i].work) {
            if (job.owner) {
                job.owner->fenceSignaled(job.fence, false);
                job.buffer->release();
                job = {};
            } else {
                job.ok = false;
            }
        }
    }
    IOLockWakeup(queueLock, queues, false);
}

void CuprumGPU::shutdown() {
    if (interrupt)
        interrupt->disable();
    IOLockLock(queueLock);
    reset();
    IOLockUnlock(queueLock);
    if (timer) {
        timer->cancelTimeout();
        loop->removeEventSource(timer);
        OSSafeReleaseNULL(timer);
    }
    if (interrupt) {
        loop->removeEventSource(interrupt);
        OSSafeReleaseNULL(interrupt);
    }
    OSSafeReleaseNULL(loop);
}

void CuprumGPU::free() {
    if (surfacesReady)
        surfaces.finish();
    if (queues) {
        for (unsigned i = 0; i < 2; ++i)
            OSSafeReleaseNULL(queues[i].buffer);
        IOFree(queues, sizeof(CuprumQueue) * 2);
    }
    for (auto &mapping : bars)
        OSSafeReleaseNULL(mapping);
    OSSafeReleaseNULL(window);
    OSSafeReleaseNULL(ranges);
    OSSafeReleaseNULL(edid);
    OSSafeReleaseNULL(screen);
    OSSafeReleaseNULL(cursor);
    if (queueLock)
        IOLockFree(queueLock);
    if (displayLock)
        IOLockFree(displayLock);
    IOService::free();
}
