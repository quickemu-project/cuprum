// SPDX-License-Identifier: GPL-3.0-only
#include "CuprumGPU.hpp"
#include "Wire.hpp"
#include <IOKit/IORangeAllocator.h>
#include <IOKit/IOLib.h>
using namespace wire;

bool CuprumGPU::hostmemAllocate(uint64_t size, uint64_t *offset) {
    if (!offset || !size || size > windowSize)
        return false;
    IORangeScalar start;
    if (!ranges->allocate((size + 4095) & ~4095ULL, &start))
        return false;
    *offset = start;
    return true;
}

void CuprumGPU::hostmemFree(uint64_t offset, uint64_t size) {
    if (offset <= windowSize && !(offset & 4095) && size && size <= windowSize - offset)
        ranges->deallocate(offset, (size + 4095) & ~4095ULL);
}

bool CuprumGPU::venusProbe() {
    bool found = false;
    for (uint32_t i = 0; i < count; ++i) {
        Pair query = {{0x108}, i, 0};
        auto &cap = caps[i];
        if (!send(&query, sizeof(query), &cap, sizeof(cap), 0x1102))
            continue;
        if (cap.id != 4 || !cap.size || cap.size > 262144)
            continue;
        void *data = IOMalloc(cap.size);
        if (!data)
            return false;
        found = getCapset(4, 0, data, cap.size);
        IOFree(data, cap.size);
    }
    auto ctx = allocateContextID();
    return found && createContext(ctx) && destroyContext(ctx);
}

bool CuprumGPU::capsetInfo(uint32_t index, uint32_t *id, uint32_t *version, uint32_t *size) {
    if (index >= count || !caps[index].id)
        return false;
    *id = caps[index].id;
    *version = caps[index].version;
    *size = caps[index].size;
    return true;
}

bool CuprumGPU::getCapset(uint32_t id, uint32_t version, void *dest, uint32_t size) {
    if (!dest || !size || size > 262144)
        return false;
    for (unsigned i = 0; i < count; ++i) {
        auto &cap = caps[i];
        if (id && cap.id == id && version <= cap.version && size <= cap.size) {
            Pair request = {{0x109}, id, version};
            return send(&request, sizeof(request), dest, size, 0x1103);
        }
    }
    return false;
}

bool CuprumGPU::createContext(uint32_t ctx) {
    struct {
        Pair info;
        char name[64];
    } request = {{{0x200, 0, 0, ctx}, 6, 4}, "Cuprum"};
    return ctx && send(&request, sizeof(request));
}

bool CuprumGPU::destroyContext(uint32_t ctx) {
    Header request = {0x201, 0, 0, ctx};
    return ctx && send(&request, sizeof(request));
}

bool CuprumGPU::attach(uint32_t ctx, uint32_t resource, bool enable) {
    Pair request = {{enable ? 0x202u : 0x203u, 0, 0, ctx}, resource, 0};
    return ctx && resource && send(&request, sizeof(request));
}

bool CuprumGPU::backing(uint32_t resource, IOBufferMemoryDescriptor *memory, uint64_t size,
                        void *blob) {
    if (!memory || !size || size > memory->getLength())
        return false;
    // QEMU hw/display/virtio-gpu.c: virtio_gpu_create_mapping_iov limits a resource to 16384
    // entries.
    uint64_t maximum = (size - 1) / 4096 + 2;
    if (maximum > 16384)
        maximum = 16384;
    auto entries = static_cast<Region *>(IOMalloc(maximum * sizeof(Region)));
    if (!entries)
        return false;
    uint64_t offset = 0;
    uint32_t n = 0;
    while (offset < size && n < maximum) {
        IOByteCount length = 0;
        uint64_t physical = memory->getPhysicalSegment(offset, &length, kIOMemoryMapperNone);
        if (!physical || !length)
            break;
        if (length > size - offset)
            length = size - offset;
        if (length > UINT32_MAX)
            length = UINT32_MAX;
        entries[n++] = {physical, uint32_t(length), 0};
        offset += length;
    }
    bool ok = false;
    if (offset == size) {
        Pair attach = {{0x106}, resource, n};
        if (blob)
            static_cast<Blob *>(blob)->entries = n;
        ok = send(blob ? blob : &attach, blob ? sizeof(Blob) : sizeof(attach), nullptr, 0, 0x1100,
                  entries, n * sizeof(Region));
    }
    IOFree(entries, maximum * sizeof(Region));
    return ok;
}

bool CuprumGPU::createBlob(uint32_t ctx, uint32_t resource, uint32_t mem, uint32_t flags,
                           uint64_t id, uint64_t size, IOBufferMemoryDescriptor *guest) {
    if (!ctx || !resource || !size)
        return false;
    Blob request = {{0x10c, 0, 0, ctx}, resource, mem, flags, 0, id, size};
    if (mem == 1)
        return backing(resource, guest, size, &request);
    return mem == 2 && !guest && send(&request, sizeof(request));
}

bool CuprumGPU::mapBlob(uint32_t resource, uint64_t offset, uint32_t *mapInfo) {
    struct {
        Pair handle;
        uint64_t offset;
    } request = {{{0x208}, resource, 0}, offset};
    uint32_t reply[2];
    if (!resource || !mapInfo || offset >= windowSize || (offset & 4095) ||
        !send(&request, sizeof(request), reply, sizeof(reply), 0x1106))
        return false;
    *mapInfo = reply[0];
    return true;
}

bool CuprumGPU::unmapBlob(uint32_t resource) {
    Pair request = {{0x209}, resource, 0};
    return resource && send(&request, sizeof(request));
}

bool CuprumGPU::unref(uint32_t resource) {
    Pair request = {{0x102}, resource, 0};
    if (!resource)
        return false;
    if (send(&request, sizeof(request)))
        return true;
    // A caller can now free guest backing. Never leave the device able to DMA to it.
    IOLockLock(queueLock);
    if (online)
        reset();
    IOLockUnlock(queueLock);
    return false;
}

bool CuprumGPU::submit3D(uint32_t ctx, uint32_t ring, uint64_t fence, const void *cs,
                         uint32_t bytes, CuprumClient *owner, bool fenced) {
    if (!ctx || ring >= 64 || !fence || !owner || bytes > 4 * 1024 * 1024 || (bytes && !cs))
        return false;
    Pair request = {{0x207, fenced ? 3u : 0u, fence, ctx, uint8_t(ring)}, bytes, 0};
    return send(&request, sizeof(request), nullptr, 0, 0x1100, cs, bytes, owner);
}
