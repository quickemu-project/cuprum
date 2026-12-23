# Install Cuprum in a disposable guest

Keep a matched, stopped copy of the guest disk, private OpenCore disk and
firmware variables. Do not use a shared OpenCore image. The guest needs
an x86_64 CPU, virtio-gpu with blob resources, a host memory window and
Venus. The first target is Ventura 13.7.8.

The ad hoc signatures need relaxed System Integrity Protection and Apple
Mobile File Integrity across the guest. On Ventura, `--set-security` sets
`csr-active-config` to `0x203` and adds `amfi_get_out_of_my_way=1`.
It does not write the system volume.

On Sonoma, Sequoia and Tahoe the default installation also puts a Metal
bundle on the system volume for Safari. This sets `0xA03`, disables
authenticated root and breaks the seal. To skip that copy, add
`--no-system-volume` to both installer commands. Safari then lacks that
path to hardware WebGL.

## Install and check

Verify the downloaded archive against the build checksums before extracting
it. Inside the guest, run these commands in the extracted `Cuprum-graphics`
directory. If several EFI partitions contain OpenCore, add
`--oc /Volumes/EFI` with the correct private mount point.

```sh
shasum -a 256 -c SHA256SUMS
sudo ./install.sh --set-security --dry-run
sudo ./install.sh --set-security
```

Restart when instructed. If the first pass only changed the security
settings, the startup job installs the driver and requests another restart.
Check `/var/log/Cuprum-finish.log` if that job fails. On Catalina, configure
guest security separately and omit `--set-security`. That installer uses
native boot caches instead of OpenCore injection.

```sh
sudo ./status.sh
./diagnostics/cuprum-probe
```

Compare the installed commit with `COMMIT`. Check the extension list and
the device name. The probe checks a Metal buffer copy, not the desktop.

## Repair or remove

After an update, the system copy can disappear. Cuprum boots from
`/Library/GPUBundles/CuprumMetal.bundle`. When the watcher asks, choose
"Reinstall" and then "Restart" to restore the Safari copy. "Not now"
defers the prompt until the next build. To ask again, run:

```sh
sudo "/Library/Application Support/Cuprum/cuprum-watch.sh" --ask
```

To remove Cuprum, run `sudo ./uninstall.sh --dry-run`, then
`sudo ./uninstall.sh` and restart. The scripts keep OpenCore configuration
backups beside `config.plist`. Removal does not restore the guest's original
security policy or a sealed snapshot.

If the desktop fails, use the `cuprumoff=1` boot argument. From Recovery
you can stage removal for the next startup of the installed guest:

```sh
./recovery/stage.sh remove "/Volumes/Macintosh HD - Data"
```

Use the actual Data volume name. If the guest cannot boot, restore the
stopped disk, OpenCore and firmware together.
