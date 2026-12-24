# Install Cuprum in a disposable guest

Cuprum is experimental. A failed installation can leave the guest unable
to boot. Shut down the VM and back up the guest disk, private OpenCore disk
and firmware variables together. Do not use a shared OpenCore image.
The x86_64 guest needs a virtio-gpu PCI device (`1af4:1050`) with blob
resources, a host memory window and Venus.

The ad hoc signatures need relaxed System Integrity Protection and Apple
Mobile File Integrity across the guest. On Big Sur, Monterey and Ventura,
`--set-security` sets `csr-active-config` to `0x203` and adds
`amfi_get_out_of_my_way=1`. It does not write the system volume.

On Sonoma, Sequoia and Tahoe the default installation also puts a Metal
bundle on the system volume for Safari. This sets `0xA03`, disables
authenticated root and breaks the seal. To skip that copy, add
`--no-system-volume` to both installer commands. Safari then lacks that
path to hardware WebGL.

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

On Sonoma, Sequoia and Tahoe, an update can remove the system copy.
Cuprum boots from `/Library/GPUBundles/CuprumMetal.bundle`. When the
watcher asks, choose "Reinstall" and then "Restart" to restore the Safari
copy. "Not now" defers the prompt until the next build. To ask again, run:

```sh
sudo "/Library/Application Support/Cuprum/cuprum-watch.sh" --ask
```

To remove Cuprum, run `sudo ./uninstall.sh --dry-run`, then
`sudo ./uninstall.sh` and restart. Use the same `--oc` option if you needed
it at installation. The scripts keep OpenCore configuration
backups beside `config.plist`. Removal does not restore the guest's original
security policy or a sealed snapshot.

If the desktop fails, use the `cuprumoff=1` boot argument. From Recovery
you can stage removal for the next startup of the installed guest:

```sh
./recovery/stage.sh remove "/Volumes/Macintosh HD - Data"
```

Use the actual Data volume name. If the guest cannot boot, restore the
stopped disk, OpenCore and firmware together.
