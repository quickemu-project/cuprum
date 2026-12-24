Seven x86_64 macOS guests passed desktop and Metal checks on a Linux host with an AMD Radeon 8060S. Each row records the Cuprum commit that passed on that guest. The tests did not cover one kit on all seven releases.

## Guest results

On every build, WindowServer used the host GPU, Finder populated the Applications window and a Metal triangle produced the expected red centre and blue corner. Safari displayed the test page and each guest shut down cleanly.

| macOS | Build | Cuprum commit | Safari WebGL | Other observations |
| --- | --- | --- | --- | --- |
| Catalina 10.15.7 | 19H15 | [`263f3b5`](https://github.com/quickemu-project/cuprum/commit/263f3b5a3d757a73ca256c7a5e1e11cbb4b6a5eb) | Not tested | Safari used Metal while scrolling. The captures did not show the left menu bar labels. |
| Big Sur 11.7.11 | 20G1443 | [`03fedd6`](https://github.com/quickemu-project/cuprum/commit/03fedd639ff21cf1c617dc64dee4f11deffe48b9) | 1 | Safari left experimental WebGL 2 off by default. |
| Monterey 12.7.6 | 21H1320 | [`9305e3f`](https://github.com/quickemu-project/cuprum/commit/9305e3f682bbdb55086f72479996978473108ff3) | 1 and 2 | Safari loaded the Metal bundle from the Data volume. |
| Ventura 13.7.8 | 22H730 | [`b3c3095`](https://github.com/quickemu-project/cuprum/commit/b3c309516e2913f7b2c184e624151d447bcde4ea) | 1 and 2 | The wallpaper displayed smoothly at 1280×800. Metal completion handlers ran in order. |
| Sonoma 14.8.9 | 23J631 | [`c886268`](https://github.com/quickemu-project/cuprum/commit/c8862685d6521a2b8dae4b0f352c3acb435006b1) | 1 and 2 | Cuprum automatically selected the system copy for Safari after restart. |
| Sequoia 15.8.4 | 24H326 | [`da93f62`](https://github.com/quickemu-project/cuprum/commit/da93f62081761c4972a07bbfa2a0dba9b22d19de) | 1 and 2 | Photos applied Mono to the whole test image. Revert restored every pixel in the comparison area. |
| Tahoe 26.7.4 to 26.7.5 | 25G429 to 25G450 | [`3ba44d9`](https://github.com/quickemu-project/cuprum/commit/3ba44d933a86d2b64e42cbeaaf530cae3af14d76) | 1 and 2 | The desktop stayed accelerated after the update removed the system copy. Reinstall and restart restored hardware WebGL. |

Each listed WebGL version returned the expected green pixel and displayed moving frames. Process samples and GPU submissions confirmed hardware rendering. A separate test on [`9305e3f`](https://github.com/quickemu-project/cuprum/commit/9305e3f682bbdb55086f72479996978473108ff3) repeated both WebGL checks on Ventura, Sonoma, Sequoia and updated Tahoe. It did not repeat the full release checks.

## Test limits

The lab used KVM, unmodified QEMU 11.2.0, virtio-gpu with blob resources, Mesa Venus and the RADV Vulkan driver. These results do not establish performance, compatibility with other GPUs or support for every Metal application.

The tests used disposable guests with reduced security settings. On Sonoma, Sequoia and Tahoe, the Safari tests used a system copy that required disabling authenticated root and breaking the system seal. See the [installation guide](https://github.com/quickemu-project/cuprum/blob/main/docs/INSTALL.md) before changing a guest.
