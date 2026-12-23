# Cuprum

Metal for macOS guest VMs. Forged by Vulkan. Delivered by Venus.

Cuprum aims to give x86_64 macOS guests access to a Linux host's GPU
without PCI passthrough or a patched QEMU. A guest application uses Metal.
Cuprum translates its work to Vulkan. Mesa Venus carries that work through
the virtual GPU to the host.

**Status:** Experimental driver for disposable x86_64 guests. Read the
[installation guide](docs/INSTALL.md) before changing guest boot security.

## Scope

Cuprum owns the graphics path, from the guest's display and Metal plug-in
to driver installation and recovery after macOS updates. Quickemu configures
the VM. Apple's guest services and UTM's SPICE tools remain separate.

The first target is Ventura 13.7.8 on a Radeon 8060S host. The desktop,
Metal command completion and hardware WebGL in Safari need separate guest
checks. Recovery after a Tahoe update is a later validation target.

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
