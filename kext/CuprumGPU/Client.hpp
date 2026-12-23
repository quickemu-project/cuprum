// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include <IOKit/IOUserClient.h>
#include <IOKit/IOLocks.h>
#include "VirtioGPUUserAPI.h"

class CuprumGPU;
struct CuprumHandle;

class CuprumClient : public IOUserClient {
    OSDeclareDefaultStructors(CuprumClient);

  public:
    bool initialise(CuprumGPU *, task_t);
    void free() override;
    IOReturn clientClose() override;
    IOReturn clientMemoryForType(UInt32, IOOptionBits *, IOMemoryDescriptor **) override;
    IOReturn externalMethod(uint32_t, IOExternalMethodArguments *, IOExternalMethodDispatch *,
                            OSObject *, void *) override;
    void fenceSignaled(uint64_t, bool);

  private:
    friend class CuprumSurfaces;
    CuprumGPU *gpu = nullptr;
    task_t task = nullptr;
    uint32_t context = 0;
    IOLock *lock = nullptr;
    bool closed = false;
    CuprumHandle *handles = nullptr, *retired = nullptr;
    uint64_t lastSubmission = 0;

    struct Submission {
        Submission *next;
        uint64_t wire, sequence;
        uint32_t ring;
    };
    IOLock *completion = nullptr;
    Submission *pending = nullptr;
    uint64_t issued[VGPU_MAX_RINGS] = {};
    bool failed = false;

    IOReturn dispatch(uint32_t, IOExternalMethodArguments &);
    IOReturn submit(IOExternalMethodArguments &);
    IOReturn waitFence(const uint64_t *, uint64_t *);
    void closeResources();
};
