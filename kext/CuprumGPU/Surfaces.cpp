// SPDX-License-Identifier: GPL-3.0-only
#include "Surfaces.hpp"
#include "Client.hpp"
#include "CuprumGPU.hpp"
#include <IOKit/IODeviceMemory.h>
#include <IOKit/IOLib.h>
#include <kern/task.h>
#include <sys/kauth.h>
#include <sys/proc.h>

struct CuprumBlob {
    CuprumBlob *next;
    task_t owner;
    uint32_t id, flags, refs, cache;
    uint64_t size, offset;
    IOBufferMemoryDescriptor *guest;
    IOMemoryDescriptor *mapping;
    uint32_t surface;
    OSObject *exported;
    uint64_t image[6];
};

struct CuprumHandle {
    CuprumHandle *next;
    CuprumBlob *blob;
    bool imported;
    uint64_t retireAfter;
};

struct CuprumTwin {
    CuprumTwin *next;
    task_t owner;
    OSObject *displaySurface;
    uint32_t surface, width, height, stride;
    uint32_t ids[2], target;
    uint64_t frame, revision;
    bool ready, shown;
};

bool CuprumSurfaces::init(CuprumGPU *device) {
    gpu = device;
    lock = IOLockAlloc();
    return lock != nullptr;
}

void CuprumSurfaces::finish() {
    if (lock)
        IOLockFree(lock);
}

static CuprumHandle **findHandle(CuprumHandle **slot, uint32_t id) {
    while (*slot && (*slot)->blob->id != id)
        slot = &(*slot)->next;
    return slot;
}

IOReturn CuprumClient::clientMemoryForType(UInt32 id, IOOptionBits *options,
                                           IOMemoryDescriptor **memory) {
    if (current_task() != task)
        return kIOReturnNotPermitted;
    IOLockLock(lock);
    auto *h = *findHandle(&handles, id);
    IOReturn status = kIOReturnNotFound;
    if (!closed && gpu->features() && h && !h->imported && h->blob->mapping) {
        *memory = h->blob->mapping;
        (*memory)->retain();
        *options = kIOMapAnywhere;
        switch (h->blob->cache) {
        case VGPU_MAP_CACHE_CACHED:
            *options |= kIOMapCopybackCache;
            break;
        case VGPU_MAP_CACHE_UNCACHED:
            *options |= kIOMapInhibitCache;
            break;
        case VGPU_MAP_CACHE_WC:
            *options |= kIOMapWriteCombineCache;
            break;
        }
        status = kIOReturnSuccess;
    }
    IOLockUnlock(lock);
    return status;
}

IOReturn CuprumSurfaces::create(CuprumClient *c, const uint64_t *in, uint64_t *out) {
    bool guest = in[0] == VGPU_BLOB_MEM_GUEST;
    if (!c->context || (!guest && in[0] != VGPU_BLOB_MEM_HOST3D) ||
        in[1] & ~uint64_t(VGPU_BLOB_FLAG_MAPPABLE | VGPU_BLOB_FLAG_SHAREABLE) || !in[2] ||
        in[2] > UINT64_MAX - PAGE_MASK || (guest && (in[3] || (in[1] & VGPU_BLOB_FLAG_SHAREABLE))))
        return kIOReturnBadArgument;
    uint64_t size = (in[2] + PAGE_MASK) & ~uint64_t(PAGE_MASK);
    if (guest && size > 16384ULL * PAGE_SIZE - guestBytes)
        return kIOReturnNoMemory;
    auto *b = static_cast<CuprumBlob *>(IOMallocZero(sizeof(CuprumBlob)));
    if (!b)
        return kIOReturnNoMemory;
    auto *h = static_cast<CuprumHandle *>(IOMalloc(sizeof(CuprumHandle)));
    if (!h) {
        IOFree(b, sizeof(*b));
        return kIOReturnNoMemory;
    }
    b->id = gpu->allocateResourceID();
    b->size = size;
    b->owner = c->task;
    b->flags = in[1];
    b->refs = 1;
    if (guest) {
        b->guest = IOBufferMemoryDescriptor::inTaskWithOptions(
            kernel_task, kIODirectionInOut | kIOMemoryKernelUserShared | kIOMemoryThreadSafe, size,
            PAGE_SIZE);
        if (b->guest)
            bzero(b->guest->getBytesNoCopy(), size);
    }
    bool made = b->id && (!guest || b->guest) &&
                gpu->createBlob(c->context, b->id, in[0], b->flags, in[3], size, b->guest);
    if (!made || !gpu->attach(c->context, b->id, true)) {
        bool released = !made || gpu->unref(b->id);
        if (b->guest && (released || !gpu->features()))
            b->guest->release();
        IOFree(h, sizeof(*h));
        IOFree(b, sizeof(*b));
        return kIOReturnIOError;
    }
    if (guest)
        guestBytes += size;
    b->next = blobs;
    blobs = b;
    *h = {c->handles, b, false, 0};
    c->handles = h;
    *out = b->id;
    return kIOReturnSuccess;
}

IOReturn CuprumSurfaces::map(CuprumBlob *b, uint64_t *out) {
    if (!(b->flags & VGPU_BLOB_FLAG_MAPPABLE))
        return kIOReturnNotPermitted;
    if (b->guest) {
        b->mapping = b->guest;
        b->cache = VGPU_MAP_CACHE_CACHED;
    } else if (!b->mapping) {
        if (!gpu->hostmemAllocate(b->size, &b->offset))
            return kIOReturnNoSpace;
        auto *bar = gpu->hostmemDescriptor();
        uint64_t start = gpu->hostmemDescriptorOffset() + b->offset;
        if (bar && start >= b->offset && start <= bar->getLength() &&
            b->size <= bar->getLength() - start) {
            // Subranges share the BAR's pager. Changing its cache mode can wait for
            // another blob's page fault while holding the IOKit lock that fault needs.
            IOByteCount span = 0;
            auto address = bar->getPhysicalSegment(start, &span, kIOMemoryMapperNone);
            if (address && !(address & PAGE_MASK) && span >= b->size &&
                b->size <= UINT64_MAX - address)
                b->mapping = IODeviceMemory::withRange(address, b->size);
        }
        if (!b->mapping || !gpu->mapBlob(b->id, b->offset, &b->cache)) {
            OSSafeReleaseNULL(b->mapping);
            gpu->hostmemFree(b->offset, b->size);
            return kIOReturnIOError;
        }
        b->cache &= 0xf;
    }
    out[0] = b->size;
    out[1] = b->cache;
    return kIOReturnSuccess;
}

CuprumTwin **CuprumSurfaces::findTwin(uint32_t surface) {
    auto **slot = &twins;
    while (*slot && (*slot)->surface != surface)
        slot = &(*slot)->next;
    return slot;
}

void CuprumSurfaces::removeTwin(CuprumTwin **slot) {
    auto *t = *slot;
    uint32_t current = gpu->scanoutBlob();
    if (current && (current == t->ids[0] || current == t->ids[1]))
        gpu->restoreScanout();
    *slot = t->next;
    t->displaySurface->release();
    IOFree(t, sizeof(*t));
}

// Remove access immediately. Detach after all earlier submissions in this context.
void CuprumSurfaces::retire(CuprumClient *c, CuprumHandle **slot) {
    auto *h = *slot;
    auto *b = h->blob;
    *slot = h->next;
    h->next = c->retired;
    h->retireAfter = c->lastSubmission;
    c->retired = h;
    if (h->imported)
        return;
    auto **p = &blobs;
    while (*p != b)
        p = &(*p)->next;
    *p = b->next;
    OSSafeReleaseNULL(b->exported);
    for (auto **t = &twins; *t;) {
        if ((*t)->ids[0] == b->id || (*t)->ids[1] == b->id)
            removeTwin(t);
        else
            t = &(*t)->next;
    }
    if (gpu->scanoutBlob() == b->id)
        gpu->restoreScanout();
    if (b->mapping) {
        while (auto *mapping = c->removeMappingForDescriptor(b->mapping)) {
            mapping->unmap();
            mapping->release();
        }
    }
}

void CuprumSurfaces::reap(CuprumClient *c, uint64_t oldestPending) {
    for (auto **slot = &c->retired; *slot;) {
        auto *h = *slot;
        if (h->retireAfter >= oldestPending) {
            slot = &h->next;
            continue;
        }
        auto *b = h->blob;
        *slot = h->next;
        gpu->attach(c->context, b->id, false);
        if (!h->imported && b->mapping && !b->guest) {
            if (gpu->unmapBlob(b->id))
                gpu->hostmemFree(b->offset, b->size);
            OSSafeReleaseNULL(b->mapping);
        }
        if (!--b->refs) {
            bool released = gpu->unref(b->id);
            if (b->guest && (released || !gpu->features())) {
                guestBytes -= b->size;
                b->guest->release();
            }
            IOFree(b, sizeof(*b));
        }
        IOFree(h, sizeof(*h));
    }
}

IOReturn CuprumSurfaces::importSurface(CuprumClient *c, uint32_t sid, uint32_t width,
                                       uint32_t height, uint64_t *out) {
    if (!c->context)
        return kIOReturnNotReady;
    auto *b = blobs;
    while (b && b->surface != sid)
        b = b->next;
    if (!b || b->image[2] != width || b->image[3] != height)
        return kIOReturnNotFound;
    auto *h = *findHandle(&c->handles, b->id);
    if (!h) {
        // Mesa can reacquire an image before its previous submissions finish.
        auto **slot = findHandle(&c->retired, b->id);
        if (*slot) {
            h = *slot;
            *slot = h->next;
        } else {
            h = static_cast<CuprumHandle *>(IOMalloc(sizeof(CuprumHandle)));
            if (!h)
                return kIOReturnNoMemory;
            if (!gpu->attach(c->context, b->id, true)) {
                IOFree(h, sizeof(*h));
                return kIOReturnIOError;
            }
            ++b->refs;
        }
        *h = {c->handles, b, true, 0};
        c->handles = h;
    }
    out[0] = b->id;
    memcpy(out + 1, b->image, sizeof(b->image));
    return kIOReturnSuccess;
}

static bool fits(const CuprumBlob *b, uint32_t width, uint32_t height, uint32_t stride,
                 uint32_t offset) {
    return width && height && stride % 4 == 0 && offset % 4 == 0 && width <= stride / 4 &&
           offset < b->size && height <= (b->size - offset) / stride;
}

IOReturn CuprumSurfaces::dispatch(CuprumClient *c, uint32_t selector,
                                  IOExternalMethodArguments &a) {
    const uint64_t *in = a.scalarInput;
    auto *out = a.scalarOutput;
    if (selector != kVGUCCreateBlob) {
        for (uint32_t i = 0; i < a.scalarInputCount; ++i)
            if (in[i] > UINT32_MAX && !(selector == kVGUCShareSurface && i == 2) &&
                !(selector == kVGUCTwinMark && i == 1))
                return kIOReturnBadArgument;
    }
    uint32_t dims[2] = {};
    OSObject *surface = nullptr;
    if (selector >= kVGUCSetTwin) {
        if (!in[0])
            return kIOReturnBadArgument;
        if (selector == kVGUCSetTwin || selector == kVGUCTwinMark) {
            char name[32] = {};
            proc_selfname(name, sizeof(name));
            if (kauth_cred_getuid(kauth_cred_get()) != 88 || strcmp(name, "WindowServer"))
                return kIOReturnNotPrivileged;
        }
        if (selector == kVGUCImportSurface || (selector != kVGUCTwinMark && in[1])) {
            auto *provider = c->getProvider();
            if (!provider ||
                provider->callPlatformFunction("cuprum.validateSurface", false,
                                               reinterpret_cast<void *>(in[0]), c->task, dims,
                                               &surface) != kIOReturnSuccess ||
                !surface)
                return kIOReturnNotPermitted;
        }
    }

    uint32_t width = dims[0], height = dims[1];
    IOLockLock(lock);
    IOReturn status = [&]() -> IOReturn {
        if (selector == kVGUCCreateBlob)
            return create(c, in, out);
        if (selector == kVGUCImportSurface)
            return importSurface(c, in[0], width, height, out);
        if (selector <= kVGUCScanoutBlob) {
            auto **slot = findHandle(&c->handles, in[0]);
            auto *h = *slot;
            if (selector == kVGUCScanoutBlob) {
                if (kauth_cred_getuid(kauth_cred_get()) != 0)
                    return kIOReturnNotPrivileged;
                if (!in[0])
                    return gpu->restoreScanout() ? kIOReturnSuccess : kIOReturnIOError;
                if (!h || h->imported || !fits(h->blob, in[1], in[2], in[3], in[4]))
                    return kIOReturnBadArgument;
                return gpu->setScanoutBlob(in[0], in[1], in[2], in[3], in[4]) ? kIOReturnSuccess
                                                                              : kIOReturnIOError;
            }
            if (!h)
                return kIOReturnNotFound;
            if (selector == kVGUCMapBlob)
                return h->imported ? kIOReturnNotPermitted : map(h->blob, out);
            retire(c, slot);
            return kIOReturnSuccess;
        }
        if (selector == kVGUCShareSurface) {
            CuprumBlob *shared = nullptr, *candidate = nullptr;
            for (auto *b = blobs; b; b = b->next) {
                if (b->surface == in[0])
                    shared = b;
                if (b->id == in[1] && b->owner == c->task)
                    candidate = b;
            }
            if (shared && shared->owner != c->task)
                return kIOReturnNotPermitted;
            if (in[1] && (!candidate || !(candidate->flags & VGPU_BLOB_FLAG_SHAREABLE) || !in[2] ||
                          in[2] > candidate->size || !in[3] || !width || !height ||
                          width != in[4] || height != in[5]))
                return kIOReturnBadArgument;
            if (shared) {
                shared->surface = 0;
                OSSafeReleaseNULL(shared->exported);
            }
            if (candidate) {
                OSSafeReleaseNULL(candidate->exported);
                surface->retain();
                candidate->exported = surface;
                candidate->surface = in[0];
                memcpy(candidate->image, in + 2, sizeof(candidate->image));
            }
            return kIOReturnSuccess;
        }
        if (selector == kVGUCSetTwin && in[1] && (width != in[2] || height != in[3]))
            return kIOReturnBadArgument;
        return updateTwin(c, selector, a, surface);
    }();
    IOLockUnlock(lock);
    OSSafeReleaseNULL(surface);
    if (status == kIOReturnSuccess && selector == kVGUCTwinMark && in[2] == 1) {
        if (auto *provider = c->getProvider())
            provider->callPlatformFunction("cuprum.wake", false, nullptr, nullptr, nullptr,
                                           nullptr);
    }
    return status;
}

IOReturn CuprumSurfaces::updateTwin(CuprumClient *c, uint32_t selector,
                                    IOExternalMethodArguments &a, OSObject *surface) {
    const auto *in = a.scalarInput;
    auto **slot = findTwin(in[0]);
    auto *t = *slot;
    if (t && t->owner != c->task)
        return kIOReturnNotPermitted;
    if (selector == kVGUCSetTwin) {
        if (!in[1]) {
            if (t)
                removeTwin(slot);
            return kIOReturnSuccess;
        }
        uint32_t second = a.scalarInputCount == 6 ? in[5] : 0;
        if (second == in[1])
            return kIOReturnBadArgument;
        unsigned found = 0;
        for (auto *b = blobs; b; b = b->next)
            if ((b->id == in[1] || b->id == second) && b->owner == c->task &&
                fits(b, in[2], in[3], in[4], 0))
                ++found;
        if (found != (second ? 2u : 1u))
            return kIOReturnBadArgument;
        auto *replacement = static_cast<CuprumTwin *>(IOMallocZero(sizeof(CuprumTwin)));
        if (!replacement)
            return kIOReturnNoMemory;
        if (t)
            removeTwin(slot);
        replacement->next = *slot;
        replacement->owner = c->task;
        surface->retain();
        replacement->displaySurface = surface;
        replacement->surface = in[0];
        replacement->ids[0] = in[1];
        replacement->ids[1] = second;
        replacement->width = in[2];
        replacement->height = in[3];
        replacement->stride = in[4];
        replacement->revision = ++revision;
        *slot = replacement;
        return kIOReturnSuccess;
    }
    if (!t || !in[1] || in[2] > 1 || in[1] < t->frame)
        return kIOReturnNotFound;
    if (in[2]) {
        if (in[1] != t->frame)
            return kIOReturnNotFound;
        t->ready = true;
    } else if (in[1] == t->frame && t->ready) {
        return kIOReturnBadArgument;
    } else if (in[1] != t->frame) {
        if (t->ids[1]) {
            uint32_t next = t->frame ? 1 - t->target : 0;
            t->target = t->ids[next] == gpu->scanoutBlob() ? 1 - next : next;
        }
        t->frame = in[1];
        // A new registration can restart the Metal frame counter before a queued flip runs.
        t->revision = ++revision;
        t->ready = false;
    }
    a.scalarOutput[0] = t->shown;
    a.scalarOutput[1] = t->target;
    return kIOReturnSuccess;
}

uint64_t CuprumSurfaces::submitted(uint32_t sid) {
    IOLockLock(lock);
    auto *t = *findTwin(sid);
    uint64_t frame = t ? t->revision : 0;
    IOLockUnlock(lock);
    return frame;
}

IOReturn CuprumSurfaces::present(uint32_t sid, uint64_t frame, uint32_t width, uint32_t height,
                                 uint64_t transactionAbs) {
    IOLockLock(lock);
    auto *t = *findTwin(sid);
    IOReturn status = kIOReturnNotFound;
    if (frame && t && t->revision == frame && t->width == width && t->height == height) {
        status = kIOReturnNotReady;
        if (t->ready) {
            bool ok = gpu->setScanoutBlob(t->ids[t->target], width, height, t->stride, 0, 2,
                                          transactionAbs);
            t->shown |= ok;
            status = ok ? kIOReturnSuccess : kIOReturnIOError;
        }
    }
    IOLockUnlock(lock);
    return status;
}
