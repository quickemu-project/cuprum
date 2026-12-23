// SPDX-License-Identifier: GPL-3.0-only
#include "Client.hpp"
#include "CuprumGPU.hpp"
#include <IOKit/IOLib.h>
#include <IOKit/IOKitKeys.h>
#include <kern/clock.h>
#include <kern/task.h>

OSDefineMetaClassAndStructors(CuprumClient, IOUserClient);

IOReturn CuprumGPU::makeClient(task_t owner, IOUserClient **handler) {
    if (!owner || !handler || owner != current_task())
        return kIOReturnBadArgument;
    if (!features() || isInactive())
        return kIOReturnOffline;
    auto *client = new CuprumClient;
    if (!client)
        return kIOReturnNoMemory;
    if (!client->initialise(this, owner)) {
        client->release();
        return kIOReturnNoMemory;
    }
    *handler = client;
    return kIOReturnSuccess;
}

IOReturn CuprumGPU::newUserClient(task_t owner, void *, UInt32 type, OSDictionary *,
                                  IOUserClient **handler) {
    if (type || !handler)
        return kIOReturnUnsupported;
    IOUserClient *client = nullptr;
    IOReturn result = makeClient(owner, &client);
    if (result != kIOReturnSuccess)
        return result;
    if (client->attach(this)) {
        if (client->start(this)) {
            *handler = client;
            return kIOReturnSuccess;
        }
        client->detach(this);
    }
    client->release();
    return kIOReturnNotAttached;
}

bool CuprumClient::initialise(CuprumGPU *device, task_t owner) {
    if (!initWithTask(owner, nullptr, 0, nullptr))
        return false;
    if (!setProperty(kIOUserClientEntitlementsKey, kOSBooleanFalse) ||
        !setProperty(kIOUserClientDefaultLockingKey, kOSBooleanTrue))
        return false;
    lock = IOLockAlloc();
    completion = IOLockAlloc();
    if (!lock || !completion)
        return false;
    task = owner;
    gpu = device;
    gpu->retain();
    return true;
}

void CuprumClient::closeResources() {
    IOLockLock(lock);
    if (!closed) {
        closed = true;
        // Reset and normal replies both drain this list. Do not detach live DMA buffers.
        IOLockLock(completion);
        while (pending)
            IOLockSleep(completion, &pending, THREAD_UNINT);
        IOLockUnlock(completion);
        IOLockLock(gpu->surfaces.lock);
        while (handles)
            gpu->surfaces.retire(this, &handles);
        gpu->surfaces.reap(this, UINT64_MAX);
        IOLockUnlock(gpu->surfaces.lock);
        if (context)
            gpu->destroyContext(context);
    }
    IOLockUnlock(lock);
}

IOReturn CuprumClient::clientClose() {
    closeResources();
    terminate();
    return kIOReturnSuccess;
}

void CuprumClient::free() {
    if (gpu) {
        closeResources();
        gpu->release();
    }
    if (lock)
        IOLockFree(lock);
    if (completion)
        IOLockFree(completion);
    IOUserClient::free();
}

IOReturn CuprumClient::externalMethod(uint32_t selector, IOExternalMethodArguments *args,
                                      IOExternalMethodDispatch *, OSObject *, void *) {
    static const uint8_t counts[kVGUCMethodCount][2] = {{0, 0}, {2, 0}, {1, 1}, {4, 1}, {1, 2},
                                                        {1, 0}, {2, 1}, {3, 1}, {5, 0}, {5, 0},
                                                        {3, 2}, {8, 0}, {1, 7}};
    if (!args || selector >= kVGUCMethodCount)
        return kIOReturnBadArgument;
    if (current_task() != task)
        return kIOReturnNotPermitted;
    if ((args->scalarInputCount != counts[selector][0] &&
         !(selector == kVGUCSetTwin && args->scalarInputCount == 6)) ||
        args->scalarOutputCount != counts[selector][1] ||
        (selector != kVGUCSubmit && (args->structureInputSize || args->structureInputDescriptor)) ||
        (selector > kVGUCGetCapset &&
         (args->structureOutputSize || args->structureOutputDescriptor)))
        return kIOReturnBadArgument;

    IOLockLock(lock);
    IOReturn result = kIOReturnOffline;
    if (!closed && gpu->features() && !isInactive()) {
        IOLockLock(completion);
        bool lost = failed;
        uint64_t oldest = UINT64_MAX;
        if (retired)
            for (auto *s = pending; s; s = s->next)
                if (s->wire < oldest)
                    oldest = s->wire;
        IOLockUnlock(completion);
        if (retired) {
            IOLockLock(gpu->surfaces.lock);
            gpu->surfaces.reap(this, oldest);
            IOLockUnlock(gpu->surfaces.lock);
        }
        result = lost ? kIOReturnIOError : dispatch(selector, *args);
    }
    IOLockUnlock(lock);
    return result;
}

IOReturn CuprumClient::dispatch(uint32_t selector, IOExternalMethodArguments &a) {
    const uint64_t *in = a.scalarInput;
    auto *out = a.scalarOutput;
    switch (selector) {
    case kVGUCGetInfo: {
        if (!a.structureOutput || a.structureOutputSize < sizeof(vgpu_info))
            return kIOReturnNoSpace;
        auto *info = static_cast<vgpu_info *>(a.structureOutput);
        bzero(info, sizeof(*info));
        info->features = gpu->features();
        info->hostmem_size = gpu->hostmemSize();
        info->pci_vendor = gpu->pciVendor();
        info->pci_device = gpu->pciDevice();
        for (uint32_t i = 0; i < gpu->capsetCount() && info->num_capsets < VGPU_MAX_CAPSETS; ++i) {
            auto slot = info->num_capsets;
            if (gpu->capsetInfo(i, &info->capset_id[slot], &info->capset_max_version[slot],
                                &info->capset_max_size[slot]))
                ++info->num_capsets;
        }
        a.structureOutputSize = sizeof(*info);
        return kIOReturnSuccess;
    }
    case kVGUCGetCapset: {
        auto *dest = a.structureOutputDescriptor;
        for (uint32_t i = 0; i < gpu->capsetCount(); ++i) {
            uint32_t id, version, size;
            if (!gpu->capsetInfo(i, &id, &version, &size) || id != in[0] || in[1] > version)
                continue;
            if (!size || size > 256 * 1024 ||
                size > (dest ? dest->getLength() : a.structureOutputSize))
                return kIOReturnNoSpace;
            void *buffer = dest ? IOMallocZero(size) : a.structureOutput;
            if (!buffer)
                return kIOReturnNoMemory;
            bool ok = gpu->getCapset(id, in[1], buffer, size);
            if (dest) {
                if (ok && dest->prepare() == kIOReturnSuccess) {
                    ok = dest->writeBytes(0, buffer, size) == size;
                    dest->complete();
                } else {
                    ok = false;
                }
                IOFree(buffer, size);
                a.structureOutputDescriptorSize = size;
            } else {
                a.structureOutputSize = size;
            }
            return ok ? kIOReturnSuccess : kIOReturnIOError;
        }
        return kIOReturnUnsupported;
    }
    case kVGUCContextInit: {
        if (context || in[0] != VGPU_CAPSET_VENUS)
            return kIOReturnBadArgument;
        uint32_t id = gpu->allocateContextID();
        if (!id || !gpu->createContext(id))
            return kIOReturnIOError;
        *out = context = id;
        return kIOReturnSuccess;
    }
    case kVGUCSubmit:
        return submit(a);
    case kVGUCWaitFence:
        return waitFence(in, out);
    default:
        return gpu->surfaces.dispatch(this, selector, a);
    }
}

IOReturn CuprumClient::submit(IOExternalMethodArguments &a) {
    const uint64_t *in = a.scalarInput;
    auto *source = a.structureInputDescriptor;
    uint64_t size = source ? source->getLength() : a.structureInputSize;
    if (!context || in[0] >= VGPU_MAX_RINGS || in[1] > 1 || size > 4 * 1024 * 1024 || size % 4)
        return kIOReturnBadArgument;
    const void *data = a.structureInput;
    void *copy = nullptr;
    if (source) {
        copy = IOMalloc(size);
        if (!copy)
            return kIOReturnNoMemory;
        bool ok = source->prepare() == kIOReturnSuccess;
        if (ok) {
            ok = source->readBytes(0, copy, size) == size;
            source->complete();
        }
        if (!ok) {
            IOFree(copy, size);
            return kIOReturnVMError;
        }
        data = copy;
    }

    uint32_t ring = in[0];
    uint64_t wire = gpu->allocateFenceID();
    uint64_t sequence = in[1] ? ++issued[ring] : 0;
    auto *s = static_cast<Submission *>(IOMalloc(sizeof(Submission)));
    if (s) {
        IOLockLock(completion);
        *s = {pending, wire, sequence, ring};
        pending = s;
        IOLockUnlock(completion);
    }
    bool sent = s && gpu->submit3D(context, ring, wire, data, size, this, in[1]);
    if (copy)
        IOFree(copy, size);
    if (!sent) {
        if (s)
            fenceSignaled(wire, false);
        if (sequence)
            --issued[ring];
        return s ? kIOReturnIOError : kIOReturnNoMemory;
    }
    lastSubmission = wire;
    *a.scalarOutput = sequence;
    return kIOReturnSuccess;
}

// Called under the queue lock. Never take the client or surface lock here.
void CuprumClient::fenceSignaled(uint64_t wire, bool ok) {
    IOLockLock(completion);
    for (auto **p = &pending; *p; p = &(*p)->next) {
        if ((*p)->wire != wire)
            continue;
        auto *s = *p;
        *p = s->next;
        IOFree(s, sizeof(*s));
        failed |= !ok;
        IOLockWakeup(completion, &pending, false);
        break;
    }
    IOLockUnlock(completion);
}

IOReturn CuprumClient::waitFence(const uint64_t *in, uint64_t *out) {
    if (in[0] >= VGPU_MAX_RINGS || !in[1] || in[1] > issued[in[0]])
        return kIOReturnBadArgument;
    uint64_t deadline;
    clock_interval_to_deadline(in[2] > UINT32_MAX ? UINT32_MAX : in[2], 1, &deadline);
    IOLockLock(completion);
    IOLockUnlock(lock);
    for (;;) {
        auto *s = pending;
        while (s && !(s->ring == in[0] && s->sequence == in[1]))
            s = s->next;
        *out = !s;
        if (!s || failed || !in[2] ||
            IOLockSleepDeadline(completion, &pending, deadline, THREAD_UNINT) != THREAD_AWAKENED)
            break;
    }
    bool lost = failed;
    IOLockUnlock(completion);
    IOLockLock(lock);
    return lost ? kIOReturnIOError : kIOReturnSuccess;
}
