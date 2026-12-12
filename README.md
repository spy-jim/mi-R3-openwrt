> ⚠️ **Not maintained.** This repository is archived and no longer updated. It is kept for reference only. See "Status" below.
![Maintenance](https://img.shields.io/badge/maintenance-no%20longer%20maintained-red.svg)
# OpenWrt 25.12 for Xiaomi Mi Router 3 (MIR3): archived experiment

> **Status: archived.** This was an attempt to build a custom OpenWrt 25.12 image for the Xiaomi Mi Router 3 (`ramips/mt7620`, `xiaomi_miwifi-r3`) that boots from the router's NAND flash. It did **not** reach that goal. It is kept as a record of what was tried, what works, and what was learned.

## What works

The `main` branch (tag [`v0.1-initramfs-ramboot`](../../releases/tag/v0.1-initramfs-ramboot)) builds an OpenWrt **initramfs kernel image** for the MIR3 through GitHub Actions. That image can be loaded into RAM from the stock U-Boot over TFTP and boots to a working OpenWrt shell. Nothing is written to flash, so it is a safe way to get a rescue environment on the router.

```text
setenv ipaddr 192.168.1.1
setenv serverip 192.168.1.3
tftpboot 0x80a00000 initramfs-kernel.bin
bootm 0x80a00000
```

## What doesn't work, and why

**No persistent NAND boot.** The MIR3 has 128 MiB of SPI-NAND behind the old Ralink/MediaTek NAND controller (`ra_nfc` / `mtk_nand` in the boot log). As far as I could determine, vanilla OpenWrt 25.12 has no driver for that controller on `ramips/mt7620`. Without it the kernel cannot see the NAND, so `ubiattach` reports `UBI is not present in the system` and the router cannot boot a UBI root filesystem. The `CONFIG_MTD_NAND_MT7620` line in `patches/inject-board.sh` does nothing without a driver that defines that symbol, because Kconfig silently ignores unknown symbols.

**`ubi-utils` and `mtd-utils` are dropped from the build.** Those packages depend on `@NAND_SUPPORT`, which only turns on when the target declares the `nand` feature. `ramips/mt7620` doesn't, so `make defconfig` silently removes them even though they are listed in `seed.config`. The initramfs therefore has no `ubiformat`. (The `experiment-nand-port` branch has a guard step that fails the build when this happens.)

**Board patches adapted from X-Wrt.** The device definition, `platform.sh` and `02_network` snippets in `patches/inject-board.sh` were adapted from X-Wrt's tree. They only cover the device layer, not the NAND driver.

## What I did instead

I used [X-Wrt](https://x-wrt.com/) ([source](https://github.com/x-wrt/x-wrt)), which is OpenWrt-based and carries MIR3 support including the NAND driver. A UBI image and kernel built for it were flashed from a RAM-booted initramfs, and the router now boots from NAND.

## Branches and tags

| Ref | Contents |
|---|---|
| `main` / tag `v0.1-initramfs-ramboot` | Last state that builds the RAM-boot initramfs |
| `experiment-nand-port` | Later attempts: guard steps after `defconfig`, NAND dependency debugging |

## Lessons learned

**1. Never use a raw `mtd write` on a NAND UBI partition.** It destroys the UBI headers and erase counters, and the router then panics with `no valid UBI magic found` and `Unable to mount root fs`. A UBI partition is written with `ubiformat <device> -f <image.ubi>`. Only the plain `kernel` partition uses `mtd erase` plus `mtd write`.

**2. Check the image magic before flashing.** A file named `*.ubi` can be something else. Here, `new-root.ubi` was a plain squashfs image (`hsqs`), which `ubiformat` rejected because it wasn't a multiple of the eraseblock size. A real UBI image starts with `UBI#`:

```sh
hexdump -C -n 4 image.ubi    # expect: 55 42 49 23  |UBI#|
```

Also check that the size is a multiple of the eraseblock size (131072 on this flash), and compare `md5sum` on both ends after copying.

**3. `make defconfig` silently drops packages with unmet dependencies.** Add a guard step that greps `.config` for every package you need and fails loudly if one is missing:

```bash
for p in ubi-utils luci-ssl block-mount kmod-usb-storage; do
  grep -q "^CONFIG_PACKAGE_$p=y" .config || { echo "MISSING: $p"; exit 1; }
done
```

**4. Check whether the kernel supports what you are trying to use.** `ubiattach` printing `UBI is not present` told me more in one line than hours of package debugging: the kernel had no UBI/NAND support at all.

**5. Back up the calibration partitions first.** `factory` (Wi-Fi calibration and MAC addresses) cannot be regenerated. Copy it off the router before flashing anything:

```sh
cat /dev/mtd3 > /tmp/factory.bin
```

Do the same for `Bootloader`, `Config` and `Bdata` (`mtd0`, `mtd1`, `mtd2`).

**6. Packages from a different build may not install.** Kernel modules (`kmod-*`) are tied to the exact kernel build, so pointing a firmware at another release's package feed is a bad idea.

## Recovery notes (MIR3)

Hardware and layout:

- MT7620A SoC, MT7612E 5 GHz Wi-Fi, 128 MiB SPI-NAND (128 KiB eraseblocks, 2048-byte pages)
- Stock Ralink U-Boot `4.2.S.1`, reachable over UART at `115200 8N1`. Press `4` at the boot menu to get the `MT7620 #` prompt.
- MTD layout: `mtd0` Bootloader, `mtd1` Config, `mtd2` Bdata, `mtd3` factory (these four are off limits), `mtd4`/`mtd5` crash, `mtd6` reserved, `mtd7` kernel_stock, `mtd8` kernel (4 MiB), `mtd9` ubi (118 MiB)

Recovery workflow that worked:

1. Run a TFTP server on a laptop (`192.168.1.3`), serving the initramfs image.
2. Boot the initramfs into RAM from U-Boot (commands above).
3. Copy the needed files to the router with `ssh root@192.168.1.1 "cat > /tmp/file" < file` (Dropbear has no SFTP; `scp -O` works too). With a volatile initramfs the SSH host keys change every boot, so use `-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null`.
4. Get `ubiformat` onto the router if the image lacks it. OpenWrt master and snapshots use `apk`, and a local package can be unpacked without installing it: `apk extract --allow-untrusted --destination /tmp/ubi file.apk`.
5. Flash:

   ```sh
   ubiformat /dev/mtd9 -f /tmp/root.ubi -y
   mtd erase kernel
   mtd write /tmp/kernel.bin kernel
   ```

6. Reboot and watch the UART output.

If you have only a squashfs rootfs and need a UBI image, build it with `ubinize` (from `mtd-utils`) on a PC, using `-m 2048 -p 128KiB -s 2048` for this flash and a config with `rootfs` and `rootfs_data` volumes.

A single bad block (`offs:6000000`) shows up in the log. That is normal NAND wear: UBI skips it.

## Repository layout

```text
.github/workflows/build-mir3.yml   GitHub Actions build
patches/files/                     Board DTS / target files copied into the OpenWrt tree
patches/inject-board.sh            Registers xiaomi_miwifi-r3 in the OpenWrt tree
seed.config                        Package selection
```

## Credits

The board definition and patches are adapted from the [X-Wrt](https://github.com/x-wrt/x-wrt) project and [OpenWrt](https://openwrt.org/). Thanks to both.

## License

GPL-2.0, in line with the OpenWrt and X-Wrt code this builds on. See `LICENSE`.
