# NixOS Embedded
Nix expressions for building NixOS images for embedded applications.

## TL;DR
```shell
export \
MACHINE=raspberry-pi-3 \
SD_CARD=/dev/sda

nix-build -A $MACHINE --out-link out-links/$MACHINE
```

## Building

### Machines
Every directory in [machines](./machines/) is an attribute of `default.nix` (except the `generic-*` bases and `common`). Select one and set the environment variable.
```shell
export MACHINE=raspberry-pi-3
```

### `nixpkgs` Version
[`nixpkgs.nix`](./nixpkgs.nix) pins a revision of `nixos-26.05-small`, which the builds and the nix shell use. The comment there says how to update it. To build with another [nixpkgs](https://github.com/NixOS/nixpkgs/) for once, pass it as an argument:
```shell
nix-build --arg nixpkgs 'fetchTarball "https://github.com/NixOS/nixpkgs/archive/nixos-26.05-small.tar.gz"' -A $MACHINE
```

### Build
```shell
nix-build -A $MACHINE --out-link out-links/$MACHINE
```

Without `-A`, `nix-build` builds all machines into one `result`:

```
result/images/<machine>/     the image to flash
result/updates/<image id>/   its update package (UKI, store slot, SHA256SUMS), see Updating
```

Single parts can be selected with `-A`, e.g. `-A $MACHINE` (the image) or `-A $MACHINE.config.system.build.sysupdate-package` (the update package).

## Flashing
Select the correct block device and set the environment variable.
```shell
export SD_CARD=/dev/sda
sudo chown $UID:$GROUPS $SD_CARD
zstd -dcf out-links/$MACHINE/sd-image/*.img.zst | dd status=progress bs=4M conv=fsync iflag=fullblock oflag=direct of=$SD_CARD && sync && eject $SD_CARD
```

After a build of all machines, the image is in `result/images/$MACHINE/` instead of `out-links/$MACHINE/sd-image/`.

## A/B images and OTA updates
Every machine builds an immutable A/B appliance image, following the [nixcademy design](https://nixcademy.com/posts/immutable-ab-system-partitions-with-nixos-for-ota-updates-with-systemd-sysupdate/) (shared code in [`machines/common/ab-image.nix`](./machines/common/ab-image.nix)):

- The board's U-Boot boots systemd-boot through UEFI, which starts a unified kernel image (UKI) from the FAT `ESP` partition.
- `/nix/store` is a read-only squashfs slot named `nix-store_<version>`. The UKI of each version pins its own slot, so an update writes the inactive slot and a new UKI, and the next boot switches over. systemd-boot keeps the previous UKI as a fallback entry.
- `/` is a small ext4 partition for state. It grows to fill the card on first boot.
- The system has no nix, no perl and no bash login shell: busybox provides the command line tools, systemd the rest ([`nixos/minification.nix`](./nixos/minification.nix)). The busybox-init machines (Luckfox, ESP32-S31) have no systemd at all ([`nixos/busybox-init.md`](./nixos/busybox-init.md)).

The initial password of `nixos` is `nixos` (serial console or SSH). `users.mutableUsers` is false on the appliance, so a password changed on the device does not persist. Set `users.users.nixos.hashedPassword` or an SSH key in `nixos/custom.nix` instead (see [`custom-template.nix`](./nixos/custom-template.nix)); an SSH key disables SSH password logins. A nixpkgs with systemd-sysupdate support is required (tested with nixos-26.05).

Every board announces itself with Avahi as `<machine>.local`, e.g. `ssh nixos@raspberry-pi-3.local` (override `networking.hostName` in `nixos/custom.nix`). It also resolves `.local` names, so `abImage.updateUrl` can point at one.

Slots are GPT partitions (`20-store-a`, `30-store-b`) on most boards. The Raspberry Pis boot only from MBR disks, so there the slots are files in `/slots` on the root partition (`abImage.slots = "file"`), loop mounted by the initrd.

### Updating
1. Set the update server and the new version in `nixos/custom.nix`:
   ```nix
   # default http://updates.lan/<image id>/. custom.nix applies to all machines and has to start with { config, ... }:
   abImage.updateUrl = "http://my-pc.local:4142/${config.system.image.id}/";
   system.image.version = "2";
   ```
   The board fetches from the URL built into the image it is running, so set the URL before building the image you flash.
2. Build everything (or only one update package with `-A`, see [Build](#build)):
   ```shell
   nix-build
   ```
3. Serve `result/updates` on the build computer. The script prints the matching `abImage.updateUrl` line:
   ```shell
   nix-shell --run serve-updates                           # port 4142
   nix-shell --run 'serve-updates -p 8080 result/updates'  # other port or directory
   ```
   A firewall on the build computer must allow the port. The `.local` name needs mDNS publishing (e.g. Avahi) on the build computer.
4. On the board: `sudo updatectl check && sudo updatectl update && sudo reboot`

Updates are manual by default. `abImage.autoUpdate = true;` enables the daily `systemd-sysupdate.timer` (the BPI-R4 Pro has it on). Updates are not signature checked yet (`Verify=no`), so only use this on a trusted network.

Kernel and bootloader updates come with the UKI. U-Boot and other firmware in raw disk areas or SPI flash are not updated.

## Banana Pi BPI-R4 Pro 8X
[`machines/bpi-r4-pro`](./machines/bpi-r4-pro/) builds a microSD image. Kernel, U-Boot and ATF are cross compiled. The rest of the system is a native aarch64 build, so the build machine needs aarch64 binfmt emulation (`boot.binfmt.emulatedSystems`).

```shell
nix-build -A bpi-r4-pro --out-link out-links/bpi-r4-pro
```

Flash it as described under [Flashing](#flashing) (at least an 8 GB card), set the boot switch to SD and connect to the USB-C debug port with `picocom -b 115200 /dev/ttyACM0`.

The bootloader prints `EMI: DDR4 4BG mode` and `DRAM: 8 GiB`, then runs `bootflow scan -lb`. If that fails it falls back to the boot menu.

## Libre Computer ROC-RK3328-CC
[`machines/roc-rk3328-cc`](./machines/roc-rk3328-cc/) builds a microSD image for the ROC-RK3328-CC ("Renegade", V1.1-A). U-Boot (`roc-cc-rk3328_defconfig`) is built from source and written to sector 64 of the image. Tested on hardware: it boots from microSD and is reachable as `roc-rk3328-cc.local`.

```shell
nix-build -A roc-rk3328-cc --out-link out-links/roc-rk3328-cc
```

Flash it as described under [Flashing](#flashing). The serial console runs at 1.5 Mbaud: `picocom -b 1500000 /dev/ttyUSB0`.

## Pine64 RockPro64
[`machines/rockpro64`](./machines/rockpro64/) builds an image for the RockPro64 (RK3399) that boots from the eMMC module. U-Boot (`rockpro64-rk3399_defconfig`, with TF-A) is built from source and written to sector 64 of the image.

```shell
nix-build -A rockpro64 --out-link out-links/rockpro64
```

Write the image to the eMMC module with a USB eMMC adapter, as in [Flashing](#flashing). Without an adapter, boot this image from microSD and stream it to the eMMC from the host. The eMMC is the `mmcblkN` whose `/sys/block/mmcblkN/device/type` reads `MMC`; the microSD card reads `SD`:

```shell
zstd -dc out-links/rockpro64/sd-image/*.img.zst | ssh nixos@rockpro64.local sudo dd of=/dev/mmcblkN bs=1M
```

Remove the microSD card before rebooting. Both disks carry the same partition and filesystem labels, so with the card inserted the system may mount the wrong one. For the same reason, insert a recovery card only when the eMMC is to be ignored.

The serial console runs at 1.5 Mbaud: `picocom -b 1500000 /dev/ttyUSB0`.

The boot ROM tries SPI NOR first, then eMMC, then microSD. A bootloader in the SPI flash therefore takes priority over the eMMC. Erase it from the SPI U-Boot prompt (`sf probe; sf erase 0 400000`) or keep it empty.

The image selects `rockchip/rk3399-rockpro64.dtb`. If Ethernet, audio or USB misbehave on your board revision, try `rk3399-rockpro64-v2.dtb` in [`hardware-configuration.nix`](./machines/rockpro64/hardware-configuration.nix).

## Globalscale ESPRESSObin / ESPRESSObin Ultra
[`machines/espressobin`](./machines/espressobin/) and [`machines/espressobin-ultra`](./machines/espressobin-ultra/) build microSD images for the Marvell Armada 3720 boards.

```shell
nix-build -A espressobin --out-link out-links/espressobin
nix-build -A espressobin-ultra --out-link out-links/espressobin-ultra
```

The Armada 3720 can't boot from microSD; it starts the bootloader in its SPI NOR flash. The images therefore carry a from-source bootloader (TF-A + Marvell DDR init + mainline U-Boot) as files on the FAT `ESP` partition (partition 1), to be written to SPI once. Mainline U-Boot then boots systemd-boot from the SD card through UEFI. The UKI carries the DTBs of all ESPRESSObin variants (v5/v7, with/without eMMC), and systemd-stub picks the one matching the board U-Boot reports. To build only the bootloader images:

```shell
nix-build -A espressobin.config.system.build.firmware
```

The DDR init must match the board's RAM; a wrong image leaves the board unbootable until UART recovery. The ESPRESSObin image ships one file per RAM configuration (the Ultra image has a single `flash-image.bin`):

| File | Board | RAM |
|---|---|---|
| `flash-image-ddr3-1g-1cs.bin` | v5 and older | DDR3 1 GB, 1 chip select |
| `flash-image-ddr3-1g-2cs.bin` | v5 and older | DDR3 1 GB, 2 chip selects |
| `flash-image-ddr3-2g.bin` | v5 and older | DDR3 2 GB |
| `flash-image-ddr4-1g.bin` | v7 | DDR4 1 GB |
| `flash-image-ddr4-2g.bin` | v7 | DDR4 2 GB |
| `flash-image.bin` (Ultra image) | Ultra | DDR4 1 GB |

All images run the CPU at 800 MHz (`CPU_800_DDR_800`), which every chip grade supports; pass `clocks` to `mkFlashImage` in [`machines/espressobin/firmware.nix`](./machines/espressobin/firmware.nix) for faster parts.

Flash the SD card, insert it and open the serial console (`picocom -b 115200 /dev/ttyUSB0`), then stop autoboot and:

```
# 1. the MAC addresses live only in the U-Boot environment: note them down
printenv ethaddr eth1addr eth2addr eth3addr
# 2. write the image matching your RAM from the SD card's first partition to SPI
bubt flash-image-ddr4-1g.bin spi mmc      # Ultra: bubt flash-image.bin spi mmc
# 3. reset to the new U-Boot, restore its default environment and the MAC addresses
reset
env default -a
setenv ethaddr xx:xx:xx:xx:xx:xx          # likewise eth1addr ... eth3addr
saveenv
boot
```

If `bubt` can't find the file, check `mmc list`: it reads from the MMC device U-Boot keeps its environment on. If the board doesn't come up afterwards, recover it over UART, as described in the [ESPRESSObin wiki](http://wiki.espressobin.net/tiki-index.php?page=Bootloader+recovery+via+UART+-+v7).

The vendor U-Boot that ships on older boards has no UEFI support and can't boot these images; flash the new bootloader first.

## NXP i.MX93 EVK
[`machines/imx93-evk`](./machines/imx93-evk/) writes the NXP boot container (`flash.bin`) at 32 KiB of the image, in front of the first partition. Set the boot switches to SD and use the console at 115200 baud (`ttyLP0`).

## Ka-Ro QS93-5210 (i.MX93)
[`machines/karo-qs93`](./machines/karo-qs93/) (Ka-Ro Electronics QS93-5210, NXP i.MX93, 1 GiB, on the QSBASE93 baseboard). The eMMC is never modified: it keeps the factory U-Boot and Linux. The image goes on a microSD card (see [Flashing](#flashing)). The factory U-Boot cannot boot UEFI, and reads only ext4, so it reads a second U-Boot (Ka-Ro's, with UEFI enabled, [`u-boot.nix`](./machines/karo-qs93/u-boot.nix)) raw from the card, where the image holds it at 1 MiB in front of the `ESP` partition. The second U-Boot then starts systemd-boot from the `ESP`. The second U-Boot keeps its environment in memory only, and both it and Linux have the eMMC disabled in their device trees. Linux is Ka-Ro's 6.6 kernel ([`linux.nix`](./machines/karo-qs93/linux.nix)) with the microSD slot enabled ([`linux-qs93-qsbase93.patch`](./machines/karo-qs93/linux-qs93-qsbase93.patch)) and one device tree which has the Ka-Ro overlays for the Ethernet ports and the GPU merged in.

Insert the card, connect the console (115200 baud, `ttyLP0`), reset the board, stop the autoboot of the factory U-Boot with a key and type:

```shell
mmc dev 1
mmc read 0x80200000 0x800 0x1000
dcache off
icache flush
go 0x80200000
```

`mmc 1` is the microSD card. The read covers the whole 2 MiB bootloader area (`0x1000` sectors from sector `0x800`). `dcache off` writes the loaded program to memory and turns the MMU off, which the second U-Boot needs; flushing the cache alone is not enough. After a 2 s delay the second U-Boot starts systemd-boot. Do not use `saveenv`: it would write to the eMMC.

**This board does not boot the image unattended.** Every reboot (an OTA update, `reboot`, a reset, a power cycle, a crash) ends in Ka-Ro's U-Boot in the eMMC, which boots the factory system or stops at its prompt, and someone has to type the commands above on the serial console. There is also no automatic fallback: if a new version does not boot, select the previous entry in the systemd-boot menu by hand. Updates do not replace the second U-Boot on the card.

Tested on hardware: the factory U-Boot starts the second U-Boot from microSD, and NixOS boots. The firmware of the module has no OP-TEE, so the second U-Boot reserves no memory for it.

## Wandboard
[`machines/wandboard`](./machines/wandboard/) (i.MX6, armv7l). The boot ROM reads U-Boot SPL at 1 KiB, where a GPT normally keeps its partition entries. The build therefore moves the GPT entry array to sector 2016, behind SPL (1 KiB) and `u-boot.img` (69 KiB). Repartitioning the card with other tools may move the entries back and overwrite the bootloader. The kernel is cross compiled from `imx_v6_v7_defconfig` and trimmed to this board (see [`linux.nix`](./machines/wandboard/linux.nix)).

## Luckfox Pico Mini B (and A)
[`machines/luckfox-pico-mini`](./machines/luckfox-pico-mini/) (Rockchip RV1103, armv7l, 64 MiB RAM), booting from microSD. Mainline does not support the SoC yet, so U-Boot (v2026.10 plus the v3 series "rockchip: Add support for the RV1103B, RV1103 and RV1106") and the kernel (7.3 plus the v3 series "Add support for the Rockchip RV1106 and RV1103") are built with those patches, vendored from patchwork in `patches/`; drop them once the series is merged. A local patch adds the SD card to the SPL boot order.

- **Status:** serial console and USB device mode (see **USB**). Ethernet is not supported: the Ethernet pads on the edge header are the raw pairs of the SoC's internal PHY (they need an external MagJack), and mainline has no driver support for the RV1106 GMAC yet. USB uses our own kernel patches ([`patches/linux/local`](./machines/luckfox-pico-mini/patches/linux/local/), written from the Rockchip 5.10 vendor kernel, not upstream): CRU resets, the RV1106 USB 2.0 PHY and the DWC3 controller in the dtsi. Untested on hardware.
- **USB:** the USB-C port runs in device mode as a composite gadget. A network (CDC NCM, works on Linux, macOS and Windows 11 without a driver; Windows 10 has no NCM driver): the board is 10.42.0.1 on `usb0`, the host gets 10.42.0.2 by DHCP (no router, no DNS, so the host does not route through the board). And a serial login on the USB serial port (CDC ACM, `ttyGS0` on the board, `/dev/ttyACM0` on a Linux host, 115200). The `usb-gadget` service in [`sd-image.nix`](./machines/luckfox-pico-mini/sd-image.nix) builds the gadget in configfs. Untested on hardware.
- **Updates:** over the USB network, with `bb-update` of busybox init (not systemd-sysupdate, [`nixos/busybox-init.md`](./nixos/busybox-init.md) section 5), manual only. The board fetches from `http://10.42.0.2:4142/<image id>/` (the host address on `usb0`, set in [`sd-image.nix`](./machines/luckfox-pico-mini/sd-image.nix); `abImage.updateUrl` of `nixos/custom.nix` is not used here). Set the new `system.image.version` in `nixos/custom.nix` and build as under [Updating](#updating) (`nix-build`, or only this machine's package with `-A luckfox-pico-mini.config.system.build.sysupdate-package`), then run `nix-shell --run serve-updates` on the host (it has to be 10.42.0.2 on the USB link, and a firewall must allow port 4142). On the board: `bb-update install`, then `reboot`. It writes the inactive store slot, names it `nix-store_<new version>` and installs the new UKI to `/boot/EFI/Linux`; the two newest UKIs are kept. To roll back, pick the previous entry in the systemd-boot menu (serial console, 3 s timeout). Untested on hardware.
- **Console:** UART2, 115200 8N1.
- **Layout:** the boot ROM reads `idbloader.img` from sector 64, the SPL loads `u-boot.img` from sector 16384 (8 MiB); the partitions start behind 16 MiB.
- **Blank the SPI NAND.** The boot ROM tries the SPI NAND before the SD card, so the factory loader there wins. Erase it in maskrom mode (`nix-shell -p rkdeveloptool`), or keep it blank.
- **Mini A:** the Mini A has no SPI NAND, so the same image should boot on it without erasing anything (the kernel has no SPI NAND driver, and the SPL tries the SD card first). Untested.
- **Unfree:** the DDR init blob comes from `rkbin`, which is unfree but redistributable. Only this package is allowed.
- **Small boot image:** the kernel is built from `tinyconfig` plus only the needed options, all built in ([`linux.nix`](./machines/luckfox-pico-mini/linux.nix)). The init is busybox ([`nixos/busybox-init.md`](./nixos/busybox-init.md)), not systemd, so the closure has no systemd, udev or perl. Stage 1 is a busybox ash script with a static busybox ([`initrd.nix`](./machines/luckfox-pico-mini/initrd.nix)): it finds the root and the store slot of this version by GPT name in `/sys/class/block`, mounts them and runs `switch_root`; on an error it checks the root file system with `e2fsck -p` before mounting it, and on an error it opens a shell on the console. The initrd is 1.3 MB zstd (3.2 MB unpacked) and the UKI is 3.4 MB. Untested on hardware.
- **RAM:** zram swap (`busyboxInit.zram`, from `zramSwap`) and a zstd initrd keep the 64 MiB usable.
- **First boot:** the `grow-root` service (`sd-image.nix`) grows the last partition (root) and its ext4 to the end of the card with `sfdisk`, `partx` and `resize2fs`. It never touches the area in front of the first partition, where the bootloader lives. Login on the console is the user `nixos` (see `nixos/configuration.nix`).

## ESP32-S31 CoreBoard-1
[`machines/esp32s31-coreboard1`](./machines/esp32s31-coreboard1/) (ESP32-S31, rv32 soft-float musl, about 11 MB RAM): Linux runs on hart 1 beside Zephyr on hart 0. Details, flashing and the build outputs are in the [machine README](./machines/esp32s31-coreboard1/README.md).

- **Init:** busybox-init ([`nixos/busybox-init.md`](./nixos/busybox-init.md)), not systemd: stock NixOS with systemd does not boot at 11 MB.
- **Root:** NFSv3 over TCP, served by the HIL runner (the ROC, [`roles/hil`](./roles/hil/README.md) option `usbNetworks.s31`) over the board's USB port as a CDC-NCM gadget (10.31.0.1 / 10.31.0.2). The export `/srv/s31` is filled with `populate-netroot` (see the machine README).
- **Status:** verified on hardware: the gadget enumerates, the NFS root boots with busybox-init, the shell works; `MemTotal` is about 11192 kB, about 6.9 MB available. Not tested on hardware: the USB stick / slot image and `bb-update` slot updates.

## Raspberry Pi 3 / Zero W
[`machines/raspberry-pi-3`](./machines/raspberry-pi-3/) (aarch64, also Pi 3 B+, CM3 and Zero 2 W) and [`machines/raspberry-pi-zero-w`](./machines/raspberry-pi-zero-w/) (armv6l). The first partition holds the Pi firmware, `config.txt` and U-Boot, which the firmware starts as its kernel (`kernel=u-boot.bin`). Edit `raspberryPi.configTxt` for firmware settings. The store slots are files, see [A/B images](#ab-images-and-ota-updates). The serial console is on the GPIO header at 115200 baud. The Zero W kernel is trimmed to the board (see [`linux.nix`](./machines/raspberry-pi-zero-w/linux.nix)). On-board Wi-Fi and Bluetooth are supported on both: the firmware is included, BlueZ (`bluetoothctl`) runs and `wpa_supplicant` is enabled, so add your networks under `networking.wireless.networks` in `nixos/custom.nix` (see `nixos/custom-template.nix`).

## Generic machines
[`machines/generic-aarch64`](./machines/generic-aarch64/) and [`machines/generic-armv7l-hf`](./machines/generic-armv7l-hf/) build images without a bootloader, for boards whose firmware in SPI or eMMC boot partitions already boots UEFI (for example U-Boot with `bootefi` or EDK2). The board specific machines import them.

## Roles
Roles are reusable sets of packages and services in [`roles/`](./roles/). A machine picks its roles in `machines/<name>/roles.nix` (`{ roles = [ "hil" ]; }`), `nixos/custom.nix` can add more. Machines without a `roles.nix` are not changed. Available roles:

- [`hil`](./roles/hil/README.md): a Zephyr hardware-in-the-loop runner with debug probe and flashing tools, USB/IP over SSH, serial and GDB ports on localhost, and optional GitHub, Forgejo and GitLab CI runners. Used by the ROC-RK3328-CC.

## CI
GitHub Actions ([`.github/workflows`](./.github/workflows/)) builds every machine:

- [`build.yml`](./.github/workflows/build.yml) runs on pushes to `main`, on pull requests and by hand. It builds the image and the update package of every machine in `ciMatrix` of `default.nix` and keeps them as artifacts for a few days. Machines with a native aarch64 userspace are built on arm runners, the cross compiled ones on x86.
- [`release.yml`](./.github/workflows/release.yml) runs on tags `v*`. It builds everything with the tag without the `v` as `system.image.version` and publishes a GitHub release with the images, the update files and one `SHA256SUMS` covering the update files. Run by hand it is a dry run: it builds version `0` and keeps the release files as an artifact.

To release:
```shell
git tag v2 && git push origin v2
```

Release images keep the default `abImage.updateUrl`, so boards do not fetch updates from GitHub by themselves: download the update files and serve them at that URL.

**Warning:** `nixos/custom.nix` is not part of the CI, so the release images have the default login `nixos` / `nixos`, with SSH password logins enabled. Only use them on a trusted network, or build your own images with your password hash or SSH key.
