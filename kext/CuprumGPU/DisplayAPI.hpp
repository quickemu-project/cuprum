// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include <stdint.h>

// CuprumDisplay forwards cuprum.* platform functions to its provider, CuprumGPU.
// Integer arguments pass through uintptr_t. The caller owns output references.
// preferredSize: uint32_t *width, uint32_t *height
// copyEDID: OSData **edid
// setScanout: IOBufferMemoryDescriptor *bgrx, width, height, bytesPerRow
// flush: x, y, width, height
// disableScanout, restoreScanout: no arguments
// setCursor: const uint32_t *bgra (64 by 64), hotspotX, hotspotY
// moveCursor: x, y, visible
// log: const char *message
// newClient: task_t owner, IOUserClient **unattached
// twinFor: surface, uint64_t *submittedFrame
// scanoutTwin: CuprumFlipRequest *request
struct CuprumFlipRequest {
    uint32_t surface, width, height;
    uint64_t frame, transactionAbs;
    bool superseded;
};
