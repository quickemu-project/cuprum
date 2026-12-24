Cuprum lets x86_64 macOS guests use Metal on a Linux host without GPU
passthrough. It uses Mesa Venus and unmodified QEMU.

**Use a disposable guest.** Cuprum requires weaker security settings inside
macOS. On Sonoma, Sequoia and Tahoe, the default installation also breaks the system
volume seal. Keep a complete backup from before installation.

## Before you install

1. [Check compatibility](https://github.com/quickemu-project/cuprum/wiki/Compatibility) for your macOS build and workload.
2. [Check the VM configuration](https://github.com/quickemu-project/cuprum/wiki/Quickemu-configuration) for Venus support.
3. [Get started](https://github.com/quickemu-project/cuprum/wiki/Getting-started) with a verified kit and check the desktop after installation.

## If something goes wrong

- [Troubleshoot installation, display and Safari problems](https://github.com/quickemu-project/cuprum/wiki/Troubleshooting).
- [Repair or remove the driver](https://github.com/quickemu-project/cuprum/blob/main/docs/INSTALL.md#repair-or-remove), including from Recovery.
- [Check the FAQ](https://github.com/quickemu-project/cuprum/wiki/FAQ) for security and hardware requirements.

## How Cuprum works

The [architecture guide](https://github.com/quickemu-project/cuprum/wiki/Architecture)
explains how Metal commands reach the host GPU and how WindowServer presents
the desktop. To build the driver or repeat the guest checks, see the
[development guide](https://github.com/quickemu-project/cuprum/blob/main/docs/development.md).
