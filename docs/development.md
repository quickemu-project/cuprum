# Developing Cuprum

Use the Nix shell for source checks. Building macOS kernel extensions and
Metal bundles requires Xcode and the corresponding SDK on a Mac.
The shell does not supply Apple's tools.

## Local checks

Run these commands at the repository root with Nix flakes enabled:

```sh
nix develop
just --list
just check
```

`just check` runs ShellCheck, shfmt, clang-format and actionlint. It verifies
the 31 pinned headers and checks staged and unstaged changes for whitespace errors.
The formatting check includes untracked, non-ignored source files.
Use `just lint correct` to apply formatting, then review the diff.
The [source checks workflow](../.github/workflows/check.yml) runs the flake
and source checks on pull requests and pushes to `main` and `ww-1129`.

## Build the graphics archive

On a Mac with Xcode 26.3, Python 3, rustup and Just, run `just build`
from a clean checkout. Tailor prints its default message before calling
[the native build](../just/project/build.sh). The build downloads and
checks Mesa 25.0.7 and the translator, then installs Rust 1.99.1 with
its source. It builds Venus into the bundle, not into the host system.

The [graphics workflow](../.github/workflows/graphics.yml) runs that hook
on macOS 15. It publishes the x86_64 archive, manifest, import report,
log and checksums in one private artefact. Match `COMMIT` inside the
archive to the run and follow [the guest instructions](INSTALL.md).
Neither a build nor the default `just test` verifies a desktop.

`MACOS_MIN` defaults to `13.0`. Values `12.0`, `11.0` and `10.15` select
older kernel interfaces. `10.14` builds a user-space preflight only.
These source paths are not claims of guest support.

## Where changes belong

| Path | Purpose |
| --- | --- |
| [`.tailor.yml`](../.tailor.yml) | Tailor configuration, shell tooling and repository defaults |
| [`flake.nix`](../flake.nix) and `flake.lock` | Development tools and pinned Nix input |
| [`justfile`](../justfile) | Project commands and the Tailor recipe loader |
| [`just/project/lint.sh`](../just/project/lint.sh) | C, C++, Objective-C and Objective-C++ formatting |
| [`kext/`](../kext/) | PCI transport, user client, framebuffer and accelerator |
| [`metal/`](../metal/) | Metal device, queues, resources and shader translation |
| [`mesa/`](../mesa/) | [Mesa 25.0.7](https://archive.mesa3d.org/mesa-25.0.7.tar.xz) build and MIT patches |
| [`packaging/`](../packaging/) | Guest scripts and [LGPL translator](https://github.com/nullmoth/nvidia-macos-driver/tree/87e524ab36f12d17c04626d6cf7fc3bde1cc63e4/translator) patches |
| [`vendor/nullmoth/`](../vendor/nullmoth/README.md) | Unmodified interface headers and their checksums |
| [`docs/architecture.md`](architecture.md) | Component boundaries, boot behaviour and update recovery |

Use Tailor's project hooks under `just/project/` for native build and test
commands. Keep generated files under `build/` and archives under `dist/`.
Do not edit files marked `Managed by Tailor`. Review `tailor measure` and
`tailor baste --verbose` before applying a Tailor update. The security
policy uses `first-fit` so that a refresh preserves the local reporting
instructions. Tailor uses the GitHub licence key `GPL-3.0`. Use the SPDX
identifier `GPL-3.0-only` in new source files.

Add dependencies from their direct upstream sources. Record the revision,
licence, notices and checksums. Keep local changes separate from imported
files. The translator pin is separate from the graphics header pin.

## Guest verification

Use a disposable guest. Save the stopped disk, OpenCore image and firmware
variables together. Record the Cuprum revision and package digest, guest
build, host GPU, Mesa driver, QEMU and virglrenderer versions. On Ventura,
confirm that the same sealed snapshot remains active. Skip steps 4 and 5
and the stock recovery trial. Test shutdown and both offline disks.

1. **Boot.** Confirm the intended transport owns the virtual GPU. Check
   the loaded extension identifiers, the active Metal bundle and the
   renderer reported by WindowServer. Verify that Finder responds to input.
2. **Render.** Draw a known colour with Metal and read it back. Compare
   the pixels and exercise completion callbacks. A listed device is not
   proof that the GPU executed the work.
3. **Test Safari.** Run WebGL 1 and 2 separately. Clear to opaque green
   and expect RGBA `0,255,0,255`, no error and no lost context. Animate a
   scene and match the active WebKit process to the Metal bundle
   and host renderer. On Ventura, check WebContent as well as WebKit.GPU.
   Verify that the page stays readable after a reload and focus change.
   A software renderer can also return green pixels.
4. **Update.** Install an actual macOS update that replaces the system
   volume. Capture the first WindowServer process, renderer, crash reports
   and login screen before accepting repair. A later reboot cannot prove
   that the first boot worked.
5. **Repair.** Confirm the desktop stays accelerated without the system
   copy. Choose Reinstall and Restart. Verify that the pending state clears
   and both Safari tests run on the GPU again.
6. **Recover.** Verify that the stock display can boot, that the independent
   guest services still respond and that the VM shuts down cleanly. Check
   the QEMU exit status, offline images and host GPU log.

Report the exact combination tested. Separate a failed check from a test
that did not run. Keep private guest data out of the repository.
