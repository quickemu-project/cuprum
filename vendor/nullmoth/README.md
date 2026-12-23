# NullMoth graphics headers

These 31 headers are unmodified files from
[NullMoth Systems and contributors](https://github.com/nullmoth/nvidia-macos-driver/tree/9b26f2568be635f99f492371d9d409112d43a1a7).
Upstream commit: `9b26f2568be635f99f492371d9d409112d43a1a7`.

Copyright (c) 2026 NullMoth Systems and contributors.
The [upstream licence declaration](https://github.com/nullmoth/nvidia-macos-driver/blob/9b26f2568be635f99f492371d9d409112d43a1a7/README.md#L198-L201)
covers both `kexts/` and `plugin/` under [GPL-3.0-only](../../LICENSE).
The licence changed after release 3.4.1. Do not substitute a release
archive for the pinned commit.

| Upstream path | Purpose |
| --- | --- |
| `kexts/NVRM/accel/iofam/*.h` and `re/*.h` | IOKit accelerator class layouts |
| `kexts/NVRM/accel/nvres_fields.h` | Resource layout by OS version |
| `kexts/NVRM/accel/nv_iop_pixel.h` | Display pixel conversion |
| `kexts/NVRM/accel/tahoe_fwd.h` | Generated forwarding declarations for Tahoe |
| `kexts/NVRMAGDC/AppleGraphicsDeviceControl_re.h` | Display control interface |
| `plugin/nvmtl_fetch_copy.h` | Framebuffer fetch through a sampled copy |

The paths in [SHA256SUMS](SHA256SUMS) match the upstream tree. Run
`just check` from the project root to verify the file contents.
For an update, review the new revision's licences and class layouts,
compare every header with its upstream Git blob, then update the pin
and checksums together. Keep generated Cuprum adaptations under `build/`.
Do not edit the upstream headers to rename classes or change method slots.
