# Install Cuprum in a disposable guest

Cuprum is experimental. A failed installation can leave the guest unable
to boot. Shut down the VM and back up the guest disk, private OpenCore disk
and firmware variables together. Do not use a shared OpenCore image.
The x86_64 guest needs a virtio-gpu PCI device (`1af4:1050`) with blob
resources, a host memory window and Venus.

The ad hoc signatures need relaxed System Integrity Protection (SIP) and Apple
Mobile File Integrity (AMFI) across the guest. Quickemu adds
`amfi_get_out_of_my_way=1` to the boot arguments. From Catalina to Ventura,
it sets `csr-active-config` to `0x203`. Cuprum does not write the system volume.

On Sonoma, Sequoia and Tahoe the default installation also puts a Metal
bundle on the system volume for Safari. This sets `0xA03`, disables
authenticated root and breaks the seal. For a manual installation, you can add
`--no-system-volume` to both installer commands. Safari then lacks that
path to hardware WebGL.

## Install before the first login

Use OpenCore v0.5.1 and a Quickemu build that installs Cuprum automatically.
Released Quickemu does not yet support automatic installation.
For a fresh x86_64 Quickemu VM on Linux, follow the normal graphical
macOS installation. Use Linux 6.13 or later, a Vulkan driver and QEMU
with Venus, blob resources and host memory on `virtio-vga-gl`.
Quickget downloads a private OpenCore disk with all four Cuprum kits.
Quickemu selects the kit for the guest's macOS release.

Leave Setup Assistant untouched on the first boot of the installed system.
Quickemu uses Apple's built-in guest agent to verify and run the kit.
Wait for the automatic restart before creating an account. If installation
stops, check `cuprum.log` in the VM directory on the host. Recovery uses the
firmware display. Existing VMs keep their configuration.

All seven releases from Catalina to Tahoe reached an accelerated desktop
at first login and passed both Metal drawing checks. Each test started from
a copy of an installed guest before account creation.
In a separate graphical installation on a blank 128 GiB disk with Quickemu
`fd8dec1` and OpenCore v0.5.1, Tahoe 26.7.5 passed the same checks and
restarted without reinstalling Cuprum.
In SPICE, Catalina lacked the menu titles on the left and some Tahoe icons
lacked detail. Big Sur briefly logged allocation and transaction errors
but kept updating the desktop.

On Tahoe, CuprumMetal excludes the account helper `mbsystemadministration`
by default because it crashed while decoding the default HEIF account picture.
WindowServer and the desktop keep using CuprumMetal.

For a separate fresh installation with `startosinstall`, first apply the SIP
and AMFI settings above to the VM's private OpenCore configuration. Then pass
the matching `Cuprum-<commit>.pkg` to `--installpackage`. Quickemu's graphical
installation uses the archive instead.

## Choose and verify a kit

Check the guest version with `sw_vers -productVersion`. Sign in to GitHub
and open a successful [Graphics run on main](https://github.com/quickemu-project/cuprum/actions/workflows/graphics.yml?query=branch%3Amain).
Under **Artifacts**, download `Cuprum-<commit>-<attempt>-<target>`.
Choose by the final number, not the host OS. These are installer targets,
not a list of verified configurations.

| Guest macOS | Target |
| --- | --- |
| Catalina 10.15 | `10.15` |
| Big Sur 11 | `11.0` |
| Monterey 12 | `12.0` |
| Ventura 13, Sonoma 14, Sequoia 15 or Tahoe 26 | `13.0` |

Unzip the download into its own directory in the guest. All targets for
one commit use the same archive name. From that directory, check the
archive and reports before extracting the kit, then check the kit files:

```sh
shasum -a 256 -c SHA256SUMS &&
  tar -xzf Cuprum-graphics-*.tar.gz &&
  cd Cuprum-graphics &&
  shasum -a 256 -c SHA256SUMS &&
  head -n 1 COMMIT deployment-target
```

Stop if a check fails, if `COMMIT` differs from the run's commit or if
`deployment-target` differs from the table. The checksums detect corruption.
They do not authenticate the download.

## Install and check

Run the commands for your guest inside `Cuprum-graphics`. Review the
preview before installing.

**Big Sur and later:** If several EFI partitions contain OpenCore, add
`--oc /Volumes/EFI` with the correct private mount point to both commands.

```sh
sudo ./install.sh --set-security --dry-run
sudo ./install.sh --set-security
```

**Catalina only:** The installer uses native boot caches, not OpenCore
injection. First disable kext signing and filesystem protections in the
guest's SIP settings and set the boot argument `amfi_get_out_of_my_way=1`.
Restart the guest. Do not pass `--oc` or `--set-security`.

```sh
sudo ./install.sh --dry-run
sudo ./install.sh
```

Restart when instructed. If the first pass only changed the security
settings, the startup job installs the driver and requests another restart.
Check `/var/log/Cuprum-finish.log` if that job fails. After the final restart,
return to `Cuprum-graphics` and run:

```sh
sudo ./status.sh
./diagnostics/cuprum-probe
```

Compare the installed commit and target with `COMMIT` and `deployment-target`.
Look for `CuprumGPU`, `CuprumGPUFramebuffer` and `CuprumGPUAccel` in the
loaded extensions. Check the device name. The probe checks a Metal buffer
copy, not the desktop.

## Repair or remove

On Sonoma, Sequoia and Tahoe, a macOS update can remove or replace
Safari's system copy. The desktop keeps using the retained Metal bundle.
If the guest used the system copy on an earlier build and authenticated
root is still disabled, the watcher automatically prepares a new unsealed
snapshot. Restart when convenient to restore hardware WebGL in Safari.
Cuprum does not restart the guest or change its security settings.

If repair fails or stops part way through, the watcher does not retry
on the same build. Check `/Library/Application Support/Cuprum/watch.log`.
To retry on a guest that used the system copy, run this command and
restart after it succeeds:

```sh
sudo "/Library/Application Support/Cuprum/sysvol.sh" install
```

To remove Cuprum, run `sudo ./uninstall.sh --dry-run`, then
`sudo ./uninstall.sh` and restart. Use the same `--oc` option if you needed
it at installation. The scripts keep OpenCore configuration
backups beside `config.plist`. Removal does not restore the guest's original
security policy or a sealed snapshot.

If the desktop fails, add `cuprumoff=1` to the guest's OpenCore boot
arguments. This disables the driver without restoring SIP or AMFI. From Recovery
you can stage removal for the next startup of the installed guest:

```sh
./recovery/stage.sh remove "/Volumes/Macintosh HD - Data"
```

Use the actual Data volume name. If the guest cannot boot, restore the
stopped disk, OpenCore and firmware together.
