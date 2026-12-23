// SPDX-License-Identifier: GPL-3.0-only
#pragma once

#include "CuprumGPU/DisplayAPI.hpp"

class IOMemoryDescriptor;

struct CuprumPlane {
    CuprumFlipRequest flip;
    IOMemoryDescriptor *memory;
    uint32_t format;
    uint32_t stride;
};
