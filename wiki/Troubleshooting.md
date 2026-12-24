## The installer cannot find virtio-gpu

If you see `No virtio-gpu PCI device (1af4:1050).`, check the [running VM's graphics device](https://github.com/quickemu-project/cuprum/wiki/Quickemu-configuration). Changing macOS security settings cannot fix a missing device.

## The guest restarted but Cuprum is missing

The first pass can change boot security without installing the driver. Let the startup job finish and follow its restart instructions. Do not start another installation while the job runs.

In the extracted `Cuprum-graphics` directory, run `sudo ./status.sh`. If the job is still pending, check `/var/log/Cuprum-finish.log`. If the boot policy did not take effect, check that the guest boots from the private OpenCore disk you configured.

## The Metal probe passes but the desktop stalls

Run this in Terminal inside macOS before and after moving a Finder window:

```sh
ioreg -r -c CuprumGPUFramebuffer -l -w 0 | grep -E 'CuprumGPUPipePresents|CuprumGPUFlipErrors'
```

Look for an increasing `CuprumGPUPipePresents` count and zero `CuprumGPUFlipErrors`. These counters track display updates, not which GPU rendered the window.

## Safari lost hardware WebGL after a macOS update

On Sonoma, Sequoia and Tahoe, an update can remove the system copy while the desktop continues to use the retained copy. If you installed the system copy, log in and unlock the guest. Choose "Reinstall", save your work and choose "Restart". If you dismissed the prompt, follow the [repair instructions](https://github.com/quickemu-project/cuprum/blob/main/docs/INSTALL.md#repair-or-remove).

## The desktop no longer starts

Use the `cuprumoff=1` boot argument to disable Cuprum. Follow the [Recovery instructions](https://github.com/quickemu-project/cuprum/blob/main/docs/INSTALL.md#repair-or-remove) to stage removal. If the guest cannot start, restore the matched backup with QEMU stopped.

## Report a failure

Include the macOS build, Cuprum commit, host GPU, QEMU version and the first step that failed in a [bug report](https://github.com/quickemu-project/cuprum/issues/new?template=bug_report.yml). Share only relevant, redacted output. The full QEMU command can contain private platform details.
