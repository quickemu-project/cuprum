Check the graphics device that Quickemu gives the macOS guest. The tests used QEMU directly, not a stock Quickemu macOS profile.

## Check the host

The Linux host needs a Vulkan driver for the physical GPU and a QEMU build with Venus support through virglrenderer. The user running QEMU needs access to the GPU's render node. On a host with several GPUs, check which one the VM uses.

## Check the running VM

Inspect the QEMU arguments locally. The [guest tests](https://github.com/quickemu-project/cuprum/wiki/Compatibility) used this graphics device:

```text
-device virtio-vga-gl,venus=on,blob=on,hostmem=2G
```

This is a QEMU argument, not a Quickemu configuration line. The tests used an EGL headless display on the host GPU's render node and a local SPICE viewer.

| Property | What to check |
| --- | --- |
| `venus=on` | QEMU offers Vulkan through virtio-gpu. OpenGL support alone is insufficient. |
| `blob=on` | The device supports shared graphics resources. |
| `hostmem=2G` | The device has a host memory window. The tests used 2 GiB, separate from the guest's 8 GiB of RAM. |

If Quickemu selects `vmware-svga`, setting `vulkan="on"` alone does not replace it. Check the macOS display options in your [Quickemu version](https://github.com/quickemu-project/quickemu). If it cannot select a Venus device for macOS, stop before changing guest security.

The [installer](https://github.com/quickemu-project/cuprum/blob/main/packaging/install.sh) checks for PCI device `1af4:1050`. It cannot confirm that the host GPU executes commands. Continue with [Getting started](https://github.com/quickemu-project/cuprum/wiki/Getting-started) to check the driver inside macOS.
