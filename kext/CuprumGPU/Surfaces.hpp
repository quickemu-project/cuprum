// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include <IOKit/IOLocks.h>
#include <IOKit/IOReturn.h>

class CuprumGPU;
class CuprumClient;
class OSObject;
struct CuprumBlob;
struct CuprumTwin;
struct CuprumHandle;
struct IOExternalMethodArguments;

class CuprumSurfaces {
  public:
    bool init(CuprumGPU *);
    void finish();
    uint64_t submitted(uint32_t surface);
    IOReturn present(uint32_t surface, uint64_t frame, uint32_t width, uint32_t height,
                     uint64_t transactionAbs = 0);

  private:
    friend class CuprumClient;
    CuprumGPU *gpu = nullptr;
    IOLock *lock = nullptr;
    CuprumBlob *blobs = nullptr;
    CuprumTwin *twins = nullptr;
    uint64_t guestBytes = 0;
    uint64_t revision = 0;

    IOReturn dispatch(CuprumClient *, uint32_t, IOExternalMethodArguments &);
    IOReturn create(CuprumClient *, const uint64_t *, uint64_t *);
    IOReturn map(CuprumBlob *, uint64_t *);
    IOReturn importSurface(CuprumClient *, uint32_t, uint32_t, uint32_t, uint64_t *);
    IOReturn updateTwin(CuprumClient *, uint32_t, IOExternalMethodArguments &, OSObject *);
    void retire(CuprumClient *, CuprumHandle **);
    void reap(CuprumClient *, uint64_t);
    CuprumTwin **findTwin(uint32_t);
    void removeTwin(CuprumTwin **);
};
