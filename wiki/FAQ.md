## Do I need a second GPU or PCI passthrough?

No. Linux keeps control of the GPU. Cuprum sends Metal work through a virtual GPU to the host's Vulkan driver. See [Architecture](https://github.com/quickemu-project/cuprum/wiki/Architecture).

## Do I need a patched QEMU?

No. The tests used unmodified QEMU with Venus support. Check the [graphics device and host configuration](https://github.com/quickemu-project/cuprum/wiki/Quickemu-configuration) before installing.

## Can I keep the system volume sealed?

On Big Sur, Monterey and Ventura, Cuprum does not need a system copy. On Sonoma, Sequoia and Tahoe, add `--no-system-volume` to both installer commands to skip it on a fresh install. You give up Safari's hardware WebGL path and the update watcher.

Either way, Cuprum needs relaxed System Integrity Protection and Apple Mobile File Integrity throughout the guest. See the [installation guide](https://github.com/quickemu-project/cuprum/blob/main/docs/INSTALL.md) for the security settings, including Catalina's separate setup.

## Does a passing Metal probe mean my application will work?

The probe copies a buffer and checks the result. It does not draw a window, run your application's shaders or check Safari. Compare your workload with the [guest test results](https://github.com/quickemu-project/cuprum/wiki/Compatibility).

## Does Cuprum provide clipboard sharing or automatic resizing?

Cuprum handles graphics. Check the guest services and SPICE tools separately for desktop integration.

## Will uninstalling restore the original security settings?

No. To return to the exact state before installation, shut down the VM and restore the guest disk, private OpenCore disk and firmware variables from the same backup.
