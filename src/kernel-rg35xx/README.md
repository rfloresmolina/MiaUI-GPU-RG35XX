# RG35XX kernel

The MiaUI kernel for the RG35XX, built from source. It is Linux 3.10.37 from
[rg35xx-cfw/s500_kernel](https://github.com/rg35xx-cfw/s500_kernel) @81cc77b592, plus `patches/0001-0026`, plus
`config/rg35xx.config`. It is compiled with Linaro GCC 4.9.4, the same compiler as the stock kernel.

It is a dedicated, monolithic kernel:
- **Built in:** the GPU driver (`pvrsrvkm`), the gamepad and the battery gauge. The rootfs needs no modules.
- **Modules:** Wi-Fi and external USB input only.
- **Removed:** debug, tracing, security and cgroup code.
- **Size:** the uImage is 3.25 MB (the stock one is 5.6 MB).

## Build

```sh
./build.sh
```

`build.sh` does three things:
1. On the first run, it unpacks the source tarball (or downloads it) and applies the patches with `git am --keep-cr`.
2. It compiles in the `koriki-soh` Docker image. The toolchain comes from the tarball at the repo root.
3. It writes `uImage-rg35xx` next to the script.

Later runs are incremental (`build/out`).

To rebuild after changing a patch, delete `build/s500_kernel-*/` and run `./build.sh` again. The patches are applied
from scratch.

Environment variables:
- `KCONFIG`: build another config.
- `BUILD_DIR`: move the build tree.
- `SRC_TARBALL`: use a local copy of the source archive.

## Install

The pre-loader boots `p1:/uImage` directly, and there is no side-by-side boot. Keep the previous kernel as a backup
before you replace it.

On the console (ADB):

```sh
mkdir -p /tmp/p1 && mount /dev/mmcblk0p1 /tmp/p1
[ -f /tmp/p1/uImage.koriki ] || cp /tmp/p1/uImage /tmp/p1/uImage.koriki   # stock kernel, kept once
# copy uImage-rg35xx from the PC to /tmp/p1/uImage, then:
sync && umount /tmp/p1 && reboot
```

From the PC with the SD card: copy `uImage-rg35xx` over `uImage` on the FAT partition (p1), and leave `uImage.koriki`
alone.

**Rollback:** copy `uImage.koriki` over `uImage` on p1, from the console or from the PC.

## Things that must stay as they are

- **`CONFIG_ASHMEM=y`.** The charging screen (`p1:/rescue/charger`) needs `/dev/ashmem`. Without it, the charger
  aborts and the screen freezes.
- **CMA 20 MB.** This is the sum of fb0 (3 pages, patch 0026), the DE MMU table and audio. fb1 (HDMI) is not allocated at
  boot (patch 0021).
- **Driver init order.** The recovered drivers (gauge, gamepad, `pvrsrvkm`) are `late_initcall_sync`. The gamepad must
  stay `/dev/input/event1`, because evmapy maps `event1.json`.
- **No `rmmod` of the vendor gauge or gamepad at run time.** They leave callbacks and a sysfs class dangling.
- **Kept on purpose:** `MAGIC_SYSRQ` (power off via sysrq), the Android LMK, and the adb + RNDIS gadget.

Each patch's commit message explains what it changes and why.
