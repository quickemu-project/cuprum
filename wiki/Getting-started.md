Use a disposable x86_64 macOS guest on Linux. Cuprum relaxes security across the guest, not just for graphics applications. Check [compatibility](https://github.com/quickemu-project/cuprum/wiki/Compatibility) before choosing a macOS build.

## Prepare the guest

1. Check the [Quickemu configuration](https://github.com/quickemu-project/cuprum/wiki/Quickemu-configuration) before changing macOS. The guest installer cannot enable Venus on the host.
2. Shut down macOS and wait for QEMU to exit. Back up the guest disk, private OpenCore disk and firmware variables together. Keep this set for recovery.
3. [Choose and verify a kit](https://github.com/quickemu-project/cuprum/blob/main/docs/INSTALL.md#choose-and-verify-a-kit) for the guest's macOS version. For example, Tahoe uses the `13.0` kit, not `26.0`.

## Install and check

Follow the [installation guide](https://github.com/quickemu-project/cuprum/blob/main/docs/INSTALL.md) inside macOS. Review the security changes before installation. On Sonoma, Sequoia and Tahoe, decide whether you need [hardware WebGL in Safari](https://github.com/quickemu-project/cuprum/wiki/FAQ#can-i-keep-the-system-volume-sealed).

After the last restart, check the installed commit and run the Metal probe as the guide describes. Look for `Metal blit and read-back passed`.

Check the desktop separately. Open Applications in Finder, move the window and close it. Check that the icons appear and the desktop redraws. If the probe passes but the desktop stalls, see [Troubleshooting](https://github.com/quickemu-project/cuprum/wiki/Troubleshooting).
