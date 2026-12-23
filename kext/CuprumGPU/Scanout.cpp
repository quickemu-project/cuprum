// SPDX-License-Identifier: GPL-3.0-only
#include "CuprumGPU.hpp"
#include "Wire.hpp"
#include <IOKit/IOLib.h>
#include <mach/mach_time.h>
using namespace wire;

void CuprumGPU::queryDisplay() {
    Header info = {0x100};
    struct {
        Rectangle area;
        uint32_t enabled, flags;
    } outputs[16];
    if (send(&info, sizeof(info), outputs, sizeof(outputs), 0x1101)) {
        preferredWidth = outputs[0].area.w;
        preferredHeight = outputs[0].area.h;
    }
    if (!(features() & 2))
        return;
    Pair query = {{0x10a}, 0, 0};
    struct {
        uint32_t size, padding;
        uint8_t bytes[1024];
    } data;
    if (send(&query, sizeof(query), &data, sizeof(data), 0x1104) && data.size &&
        data.size <= sizeof(data.bytes)) {
        edid = OSData::withBytes(data.bytes, data.size);
        if (edid)
            setProperty("EDID", edid);
    }
}

bool CuprumGPU::image(IOBufferMemoryDescriptor *memory, uint32_t width, uint32_t height,
                      uint32_t format, uint32_t *resource) {
    uint32_t id = allocateResourceID();
    struct {
        Pair info;
        uint32_t width, height;
    } request = {{{0x101}, id, format}, width, height};
    if (!id || !send(&request, sizeof(request)))
        return false;
    if (!backing(id, memory, uint64_t(width) * 4 * height)) {
        unref(id);
        return false;
    }
    *resource = id;
    return true;
}

bool CuprumGPU::scanout(IOBufferMemoryDescriptor *memory, uint32_t width, uint32_t height,
                        uint32_t stride) {
    uint32_t replacement = 0;
    if (memory && (!width || !height || (stride & 3) || width > stride / 4 ||
                   uint64_t(stride) * height > memory->getLength() ||
                   !image(memory, stride / 4, height, 2, &replacement)))
        return false;
    Scanout select = {{0x103}, {0, 0, width, height}, 0, replacement};
    if (!send(&select, sizeof(select))) {
        if (replacement)
            unref(replacement);
        return false;
    }

    modeset = mach_absolute_time();
    __atomic_store_n(&currentBlob, 0, __ATOMIC_RELEASE);
    if (memory)
        memory->retain();
    if (screenID)
        unref(screenID);
    OSSafeReleaseNULL(screen);
    screen = memory;
    screenID = replacement;
    screenWidth = width;
    screenHeight = height;
    pitch = stride;
    return true;
}

bool CuprumGPU::flush(uint32_t x, uint32_t y, uint32_t width, uint32_t height) {
    if (scanoutBlob())
        return true;
    if (!screenID || x >= screenWidth || y >= screenHeight || !width || width > screenWidth - x ||
        !height || height > screenHeight - y)
        return false;
    Rectangle rect = {x, y, width, height};
    Transfer upload = {{0x105}, rect, uint64_t(y) * pitch + uint64_t(x) * 4, screenID, 0};
    Flush damage = {{0x104}, rect, screenID, 0};
    return send(&upload, sizeof(upload)) && send(&damage, sizeof(damage));
}

bool CuprumGPU::restoreScanout() {
    IOLockLock(displayLock);
    bool ok = true;
    if (scanoutBlob()) {
        Scanout select = {{0x103}, {0, 0, screenWidth, screenHeight}, 0, screenID};
        ok = send(&select, sizeof(select));
        if (ok) {
            __atomic_store_n(&currentBlob, 0, __ATOMIC_RELEASE);
            if (screenID)
                ok = flush(0, 0, screenWidth, screenHeight);
        }
    }
    IOLockUnlock(displayLock);
    return ok;
}

bool CuprumGPU::setScanoutBlob(uint32_t resource, uint32_t width, uint32_t height, uint32_t stride,
                               uint32_t offset, uint32_t format, uint64_t transactionAbs) {
    if (!resource)
        return restoreScanout();
    if (!width || !height || width > stride / 4 || (stride & 3) || (offset & 3))
        return false;
    IOLockLock(displayLock);
    bool ok = false;
    if (!transactionAbs ||
        (transactionAbs > modeset && width == screenWidth && height == screenHeight)) {
        Rectangle rect = {0, 0, width, height};
        BlobScanout select = {
            {{0x10d}, rect, 0, resource}, width, height, format, 0, {stride}, {offset}};
        Flush damage = {{0x104}, rect, resource, 0};
        if (send(&select, sizeof(select))) {
            __atomic_store_n(&currentBlob, resource, __ATOMIC_RELEASE);
            ok = send(&damage, sizeof(damage));
        }
    }
    IOLockUnlock(displayLock);
    return ok;
}

bool CuprumGPU::cursorAction(bool update) {
    if (!cursor)
        return true;
    if (!cursorID && !image(cursor, 64, 64, 1, &cursorID))
        return false;
    if (update && visible) {
        Transfer upload = {{0x105}, {0, 0, 64, 64}, 0, cursorID, 0};
        if (!send(&upload, sizeof(upload)))
            return false;
    }
    Cursor request = {{update ? 0x300u : 0x301u}, 0,    cursorX, cursorY, 0,
                      visible ? cursorID : 0,     hotX, hotY,    0};
    return send(&request, sizeof(request));
}
