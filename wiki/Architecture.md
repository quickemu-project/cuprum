Cuprum lets macOS applications render with the Linux host's GPU without passing the GPU through to the guest. The host keeps control of the GPU and runs unmodified QEMU.

![Metal applications and WindowServer render through Mesa Venus and QEMU. Only WindowServer requests desktop presentation through the accelerator and framebuffer.](https://raw.githubusercontent.com/quickemu-project/cuprum/main/docs/architecture.svg)

## Rendering and presentation

Follow the solid arrows for a Metal application. Cuprum translates shaders to SPIR-V and encodes the work as Vulkan commands. Mesa Venus sends those commands through virtio-gpu to QEMU. On the host, virglrenderer passes the work to the Vulkan driver. An application can read back the result without displaying a frame.

WindowServer also renders through Venus. Follow the dashed arrows to see how it asks the accelerator and framebuffer to display the desktop. A successful Metal buffer copy proves that the guest can move data, not that Finder can display a window.

## After a macOS update

On Sonoma, Sequoia and Tahoe, WindowServer can start with the Metal bundle on the Data volume even if an update removes Safari's system copy. The [installation guide](https://github.com/quickemu-project/cuprum/blob/main/docs/INSTALL.md) explains how to restore that copy.

See the [driver design](https://github.com/quickemu-project/cuprum/blob/main/docs/architecture.md) for component responsibilities and boot behaviour. The [guest results](https://github.com/quickemu-project/cuprum/wiki/Compatibility) identify the builds that passed each check.
