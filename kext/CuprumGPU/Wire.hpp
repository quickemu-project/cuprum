// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include <stdint.h>

// Little-endian x86_64. Layouts follow Virtio 1.3 sections 2.7, 4.1 and 5.7:
// https://docs.oasis-open.org/virtio/virtio/v1.3/virtio-v1.3.html
// Venus extensions:
// https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git/tree/include/uapi/linux/virtio_gpu.h
namespace wire {
struct Header {
    uint32_t opcode, flags;
    uint64_t fence;
    uint32_t context;
    uint8_t ring, padding[3];
};
struct Pair {
    Header header;
    uint32_t first, second;
};
struct Blob {
    Header header;
    uint32_t resource, memory, flags, entries;
    uint64_t id, bytes;
};
struct Region {
    uint64_t address;
    uint32_t bytes, reserved;
};
struct Rectangle {
    uint32_t x, y, w, h;
};
struct Scanout {
    Header header;
    Rectangle area;
    uint32_t output, resource;
};
struct Flush {
    Header header;
    Rectangle area;
    uint32_t resource, reserved;
};
struct BlobScanout {
    Scanout plane;
    uint32_t width, height, format, reserved;
    uint32_t strides[4], offsets[4];
};
struct Transfer {
    Header header;
    Rectangle area;
    uint64_t offset;
    uint32_t resource, reserved;
};
struct Cursor {
    Header header;
    uint32_t output, x, y, reserved, resource, hotX, hotY, padding;
};
static_assert(sizeof(Header) == 24 && sizeof(Pair) == 32 && sizeof(Blob) == 56 &&
                  sizeof(Region) == 16,
              "virtio-gpu control packet");
static_assert(sizeof(Scanout) == 48 && sizeof(BlobScanout) == 96 && sizeof(Transfer) == 56 &&
                  sizeof(Cursor) == 56,
              "virtio-gpu display packet");
} // namespace wire
