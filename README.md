<!-- tailor:social-header:start -->
<p align="center">
  <a href="https://quickemu.wimpys.world/"><picture><source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/hero-dark.svg"><img src="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/hero-light.svg" alt="Cuprum"></picture></a>
</p>
<!-- tailor:social-header:end -->

<!-- tailor:social-links:start -->
<p align="center">
  <a href="https://bsky.app/profile/wimpys.world"><picture><source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/link-bluesky-dark.svg"><img src="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/link-bluesky-light.svg" alt="Bluesky"></picture></a>
  <a href="https://wimpysworld.social/@martin"><picture><source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/link-mastodon-dark.svg"><img src="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/link-mastodon-light.svg" alt="Mastodon"></picture></a>
  <a href="https://linkedin.com/in/martinwimpress"><picture><source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/link-linkedin-dark.svg"><img src="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/link-linkedin-light.svg" alt="LinkedIn"></picture></a>
</p>
<!-- tailor:social-links:end -->

<!-- tailor:social-community:start -->
<p align="center">
  <a href="https://discord.com/invite/vUsydfP"><picture><source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/community-dark.svg"><img src="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/community-light.svg" alt="Discord community"></picture></a>
</p>
<!-- tailor:social-community:end -->

**Cuprum gives an x86_64 macOS virtual machine access to the Linux host's GPU
through Metal.** The host keeps the GPU. You do not need PCI passthrough or
a patched QEMU.

> [!WARNING]
> **Experimental driver. Use a disposable guest.** Installation weakens guest
> security. On Sonoma, Sequoia and Tahoe, the default installation also breaks
> the system volume seal. Uninstalling the driver does not reverse these changes.

![Finder showing the Applications folder on an accelerated macOS Ventura desktop in QEMU](docs/images/desktop.png)

*macOS Ventura 13.7.8 at 1280 × 800. WindowServer rendered this desktop on
the host's AMD Radeon 8060S through Mesa Venus.*

## What works

All seven guests passed the accelerated desktop, Finder input, Metal triangle,
Safari text and clean shutdown checks. We tested each release separately on
one Linux host with the Mesa RADV driver. We did not test one kit across all
seven guests.

| macOS guest | Kit target | Hardware WebGL in Safari |
| --- | --- | --- |
| Tahoe 26.7.4 and 26.7.5 | `13.0` | WebGL 1 and 2, including after update and repair |
| Sequoia 15.8.4 | `13.0` | WebGL 1 and 2 |
| Sonoma 14.8.9 | `13.0` | WebGL 1 and 2 |
| Ventura 13.7.8 | `13.0` | WebGL 1 and 2 |
| Monterey 12.7.6 | `12.0` | WebGL 1 and 2 |
| Big Sur 11.7.11 | `11.0` | WebGL 1 only. Experimental WebGL 2 stayed off. |
| Catalina 10.15.7 | `10.15` | Not tested |

In Safari 26, WebGL needs a guest with at least four CPU cores. With fewer
cores, the canvas stays blank. Threads do not count: on a host with SMT, set
`cpu_cores="8"` in the Quickemu configuration to give the guest four cores.

See the [compatibility results](https://github.com/quickemu-project/cuprum/wiki/Compatibility) for the exact macOS
builds, driver commits and limits of each test.

<!-- tailor:social-stats:start -->
<p align="center">
  <a href="https://github.com/quickemu-project/cuprum/pulse"><picture><source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/stats-dark.svg"><img src="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/stats-light.svg" alt="Cuprum statistics"></picture></a>
</p>
<!-- tailor:social-stats:end -->

## Install

The tests above used QEMU directly. For [fresh VMs](docs/INSTALL.md#install-before-the-first-login),
use OpenCore v0.5.1 and a Quickemu build that installs Cuprum automatically.
Released Quickemu lacks automatic installation. Check
the running VM before changing guest security. A stock macOS profile can
select `vmware-svga` instead of virtio-gpu.

1. [Check the VM configuration](https://github.com/quickemu-project/cuprum/wiki/Quickemu-configuration). You need
   a Vulkan driver on Linux and QEMU with virtio-gpu, Venus, blob resources
   and a host memory window.
2. Shut down the guest. Back up the guest disk, its own OpenCore disk and
   the firmware variables together. Do not share this OpenCore disk with other VMs.
3. [Choose a graphics kit and verify it](docs/INSTALL.md) before installation.
   The kit target in the table is a deployment target, not the host OS version.

After the last restart, [check Metal and the desktop separately](https://github.com/quickemu-project/cuprum/wiki/Getting-started#install-and-check).
If the desktop fails, use the [recovery instructions](docs/INSTALL.md#repair-or-remove).

## How it works

The Cuprum Metal plug-in translates shaders to SPIR-V and records Vulkan
commands. Mesa Venus sends the work through virtio-gpu to QEMU. On the host,
virglrenderer submits it to the Vulkan driver. WindowServer also requests
presentation through the framebuffer. An off-screen render needs no display flip.

![Rendering and desktop presentation in the macOS guest and on the Linux host](docs/architecture.svg)

When you use [Quickemu](https://quickemu.wimpys.world/), it configures the VM.
Cuprum handles graphics. It does not replace Apple's guest services or UTM's SPICE tools.

## Documentation and support

- [Cuprum wiki](https://github.com/quickemu-project/cuprum/wiki), [troubleshooting](https://github.com/quickemu-project/cuprum/wiki/Troubleshooting) and [frequently asked questions](https://github.com/quickemu-project/cuprum/wiki/FAQ)
- [Architecture overview](https://github.com/quickemu-project/cuprum/wiki/Architecture) and [driver design](docs/architecture.md)
- [Build and test Cuprum](docs/development.md). For local source checks, run `nix develop --command just check`.
- [Get help](SUPPORT.md), [contribute](CONTRIBUTING.md) or [report a vulnerability privately](SECURITY.md).

## Licence and acknowledgements

Cuprum uses the [GNU General Public License, version 3 only](LICENSE)
(`GPL-3.0-only`). Thanks to [NullMoth Systems and contributors](vendor/nullmoth/README.md)
for the graphics interfaces and Metal work, and to the Mesa, virglrenderer
and QEMU projects for the virtual GPU stack. See the [distribution notices](packaging/NOTICE)
and [shader translator credits](packaging/translator/NOTICE).

<!-- tailor:social-contributors:start -->
<p align="center">
  <a href="https://github.com/quickemu-project/cuprum/graphs/contributors"><picture><source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/contributors-dark.svg"><img src="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/contributors-light.svg" alt="Cuprum contributors"></picture></a>
</p>
<!-- tailor:social-contributors:end -->

<!-- tailor:social-footer:start -->
<p align="center">
  <a href="https://tailor.wimpys.world"><picture><source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/footer-dark.svg"><img src="https://raw.githubusercontent.com/quickemu-project/cuprum/social-assets/footer-light.svg" alt="Fitted by Tailor"></picture></a>
</p>
<!-- tailor:social-footer:end -->
