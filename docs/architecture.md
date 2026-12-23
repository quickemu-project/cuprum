# Cuprum design and architecture

Cuprum will expose a Metal device to macOS applications in a virtual machine.
The guest driver will use Vulkan through Mesa Venus. The host will run
unmodified QEMU and retain control of the physical GPU.

This document describes the intended behaviour, not a record of guest tests.
The first target is x86_64 macOS Ventura on Linux with an AMD Radeon 8060S
and Mesa RADV.

## How a frame reaches the display

```mermaid
flowchart TB
    subgraph Guest["macOS guest"]
        App["Metal application or WindowServer"] --> Plugin["Cuprum Metal plug-in"]
        Plugin -->|Metal shader| Translator["Shader translator"]
        Translator -->|SPIR-V| Plugin
        Plugin -->|Vulkan commands and resources| Venus["Mesa Venus Vulkan driver"]
        Venus -->|User client| Accel["IOKit accelerator"]
        Accel --> Transport["virtio-gpu transport"]
        Accel -->|Completed display surface| FB["Framebuffer"]
        FB -->|Scanout and flush| Transport
    end
    subgraph Host["Linux host"]
        QEMU["QEMU virtio-gpu"] --> Renderer["virglrenderer"]
        Renderer --> Vulkan["Host Vulkan driver and GPU"]
        QEMU --> Display["VM display"]
    end
    Transport <-->|Virtqueues and shared buffers| QEMU
```

Rendering and presentation have different completion points. A successful
Vulkan submission does not mean the display has finished reading the surface.

1. The Metal plug-in records the application's commands and resource bindings.
   A shader translator converts Metal shader code to SPIR-V. The plug-in
   uses the translated shaders to create Vulkan pipelines.
2. The guest Venus driver encodes Vulkan operations. The accelerator provides
   a user client for memory mappings, submissions and completion events.
   The transport sends commands through virtio-gpu to the host.
3. The host renderer decodes the Venus stream and submits work to the host
   Vulkan driver. Completion travels back to the guest. The plug-in must
   deliver each command buffer's completion exactly once, including errors.
4. For a desktop frame, WindowServer presents the completed surface. The
   framebuffer selects the surface for display. The driver keeps it alive
   until the display releases it. An off-screen render needs no display flip.

## Responsibilities

| Component | Owns | Does not own |
| --- | --- | --- |
| Transport | Device negotiation, queues, shared resources, fences and reset | Metal objects or application policy |
| Framebuffer | Modes, display surfaces, scanout and presentation timing | Shader translation |
| Accelerator | IOKit graphics interfaces, per-process handles and display access | VM configuration |
| Metal plug-in | Devices, command buffers, pipelines, textures and completion callbacks | Privileged system changes |
| Installer and update watcher | Driver copies, boot configuration, repair and removal | Clipboard, serial ports, ballooning or video codecs |

Quickemu selects the host render node and configures QEMU. The host must
provide Venus, blob resources and a host memory window. Check the active VM
configuration, not just the host's Vulkan device list. A stock display
remains the recovery path when the required features are missing.

Use C++ for IOKit and Objective-C or Objective-C++ for Metal. Keep the guest
user-client interface small. Validate buffer lengths, offsets and handle
ownership before mapping resources. On process exit or device reset, stop
accepting work, finish outstanding requests with an error where necessary
and release mappings. Do not pass kernel pointers to clients.

## Boot and installation

On Big Sur and later, put only the transport in the VM's OpenCore image. Install the
framebuffer and accelerator in the guest's auxiliary kernel collection.
The transport must leave the firmware display available during macOS
installation and Recovery. Do not claim the display until the accelerator
and a loadable Metal plug-in are available.

Keep a matched set of the guest disk, OpenCore image and firmware variables
before changing boot settings. Record the previous settings so removal can
restore them. Do not replace Apple's guest agent, serial or balloon drivers.
UTM supplies SPICE integration independently.

On Catalina, use the native boot caches for all three extensions instead.
Ventura does not need a system copy. Its WebKit content processes can
select the Metal device directly.

### Surviving a macOS update on Sonoma, Sequoia and Tahoe

WindowServer can start before a launch daemon. A boot link into the system
volume can therefore fail before any repair job runs. An OS update replaces
that volume, but it leaves the Data volume intact.

Use two names for the same driver build. The boot name always resolves to
the retained bundle under `/Library/GPUBundles`. A second name resolves to
the copy in `/System/Library/Extensions` that Safari's GPU process can load.
Never repoint the boot name at the system volume.

| State | Desktop | Action |
| --- | --- | --- |
| Boot | Use the retained bundle immediately | Start with no persistent selection of the system copy. |
| Matching system copy | Keep existing clients running | Select the verified system copy in the accelerator registry for new clients. |
| Missing or stale copy | Continue on the retained bundle | Wait for an interactive user. Explain that Safari hardware WebGL needs repair. |
| Reinstall accepted | Keep using the retained bundle | Prepare a new system snapshot, record the pending build and offer Restart. |
| Restart complete | Start with the retained bundle | Verify the active system copy before selecting it and clearing the pending state. |

The registry selection expires on reboot. A declined repair must not disable
desktop acceleration. If WindowServer repeatedly fails to start, withdraw
acceleration to avoid a login loop. The watcher must not reset that guard.

The system copy has a security cost. The target configuration relaxes
System Integrity Protection and Apple Mobile File Integrity, disables
authenticated root and breaks the guest's system seal. Explain these changes
before installation. Keep them confined to the guest. Removing a file alone
does not restore a sealed system snapshot.

## Compatibility and acceptance

Treat kernel class layouts, method slots and Metal interfaces as specific to
a macOS build. Verify them before enabling a new release. A successful link
does not prove that WindowServer can use the driver.

The Ventura milestone needs a populated Finder window, correct Metal pixels
and ordered completions, readable Safari pages, hardware WebGL and a clean
shutdown. The Tahoe milestone adds a real update and recovery. See the
[verification procedure](development.md#guest-verification).

## Primary references

- [QEMU virtio-gpu device and Venus configuration](https://www.qemu.org/docs/master/system/devices/virtio/virtio-gpu.html)
- [Mesa Venus driver](https://docs.mesa3d.org/drivers/venus.html)
- [Apple Metal documentation](https://developer.apple.com/documentation/metal)
- [NullMoth graphics interfaces and licence](../vendor/nullmoth/README.md)
- [metal2vulkan shader translator](https://github.com/steelbrain/metal2vulkan)
