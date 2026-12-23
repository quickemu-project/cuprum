# Cuprum

Metal for macOS guest VMs. Forged by Vulkan. Delivered by Venus.

Cuprum aims to give x86_64 macOS guests access to a Linux host's GPU
without PCI passthrough or a patched QEMU. A guest application uses Metal.
Cuprum translates its work to Vulkan. Mesa Venus carries that work through
the virtual GPU to the host.

**Status:** Design and development tools. There is no driver to install yet.

## Scope

Cuprum owns the graphics path, from the guest's display and Metal plug-in
to driver installation and recovery after macOS updates. Quickemu configures
the VM. Apple's guest services and UTM's SPICE tools remain separate.

The first target is a Tahoe desktop on an AMD Radeon host. Success means
that WindowServer stays accelerated through an OS update and that Safari
renders WebGL 1 and 2 on the GPU after recovery.

## Development

From the repository root, run the local checks with Nix:

```sh
nix develop --command just check
```

- [Design and architecture](docs/architecture.md) explains the rendering path, boot sequence and recovery.
- [Development guide](docs/development.md) covers tools, source layout and guest validation.
- [Contributing](CONTRIBUTING.md) and [security reports](SECURITY.md) explain how to get involved.

## Licence

Cuprum uses the [GNU General Public License, version 3 only](LICENSE)
(`GPL-3.0-only`). The [NullMoth headers](vendor/nullmoth/README.md)
retain their upstream notices.
