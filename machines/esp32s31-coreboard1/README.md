# ESP32-S31-Function-CoreBoard-1 (Linux boot pieces)

The S31 as a nixos-arm machine: the firmware and kernel as Nix derivations (`pkgs/`) and a NixOS
system with busybox as PID 1 (`nixos/busybox-init.nix`, no systemd, no initrd) on a USB stick.

Hart 0 runs Zephyr, hart 1 runs OpenSBI and Linux from PSRAM (rv32ima, no FPU, ilp32, about 11 MB
RAM for Linux). The sources are the Linux port
[annoyedmilk/esp32-s31-linux](https://github.com/annoyedmilk/esp32-s31-linux) at 3e17998, with the 13
commits of the local branch `zephyr-host` as `esp32-s31-linux-patches/` (`git format-patch
3e17998..zephyr-host`). `pkgs/default.nix` does what its `scripts/build-nobr.sh` does, without the INITRAMFS_USERLAND variant.

## Built

| attribute    | result                                                              |
|--------------|---------------------------------------------------------------------|
| `opensbi`    | `fw_jump.bin` (OpenSBI, `ESP32S31_HOST=zephyr`)                      |
| `kernel`     | `Image` (Linux 7.3.5 with the port) and `linux.size` (size manifest) |
| `zsdr-tools` | static `zsdr_cat` and `zsdr_tcp` for `/dev/zsdr0`                    |
| `busybox`    | static busybox of the target, as a smoke test of the userland        |
| `flash`      | `fw_jump.bin`, `Image`, `linux.size` and `flash.txt`                 |

```
nix-build machines/esp32s31-coreboard1/pkgs -A flash
```

The cross gcc and musl for rv32ima/ilp32 are not in the binary cache: the first build compiles gcc
(about an hour).

## The machine

```
nix-build -A esp32s31-coreboard1                                              # the stick image
nix-build -A esp32s31-coreboard1.config.system.build.sysupdate-package        # the update package
nix-build machines/esp32s31-coreboard1/pkgs -A flash-stick --arg zephyrBin ./zephyr.bin
```

`result/sd-image/nixos-esp32s31-coreboard1_<version>.img.zst` is a GPT disk (write it with
`zstdcat ... | dd of=/dev/sdX bs=1M`; it also works on an SD card unchanged) with

| partition    | content                                                                   |
|--------------|---------------------------------------------------------------------------|
| `root`       | slot A, ext4 of `s31.slotSizeMiB` (default 256) MiB, the closure of the system and `/sbin/init`, active |
| `root-spare` | slot B, the same size, empty                                              |
| `data`       | 32 MiB ext4, mounted on `/var` (logs, state)                              |

The build fails when a slot would have less than 32 MiB free, so a later, bigger system still
fits (`dd` of an update into the slot). Home directories are on the slot and are lost on an
update; keep what matters in `/var`.

### Kernel command line

It is built into the Image (`CONFIG_CMDLINE`, with `CONFIG_CMDLINE_FORCE=y` in the config of the
port): neither a device tree `bootargs` nor Zephyr changes it, and `boot.kernelParams` of the NixOS
configuration is informational (busyboxInit takes the console from it). The port's own Image roots
on `PARTUUID=45533331-02`, which the A/B scheme cannot use because an update swaps the names, not
the identifiers. `kernel-stick` (and `flash-stick`) in `pkgs/` is the same kernel with
`earlycon=sbi console=ttyS0,115200 clk_ignore_unused root=PARTLABEL=root rootfstype=ext4 rootwait
rootflags=errors=remount-ro rw`. `rootwait` is needed for the USB stick (it appears after the
kernel starts), `rw` because the fstab mounts `/` read-write. No `init=`: the slots have
`/sbin/init`. Write `flash-stick`, not `flash`.

### Slots

`bb-update` writes the other slot and its activate hook swaps the GPT names of the two. The slots
are the nodes `/dev/s31-slot-a` and `-b`, `/var` is `/dev/s31-data`: `earlyCommands` makes them
from partitions 1 to 3 of the disk that holds `/`, so nothing names the USB stick (`/dev/sda`).
They are not by-partuuid links: busybox blkid does not print the PARTUUID. Updates are manual
(`auto = false`): `bb-update slots`, `bb-update install`.

### Login and network

There is no root password, so the console `ttyS0` is a root shell (`busyboxInit.console.login =
"shell"`, for bring-up). When `nixos/custom.nix` sets a password for root
(`users.users.root.hashedPassword`), it is a `login` prompt instead. A USB Ethernet adapter
(`eth0`, the drivers are built in) gets its address from `busyboxInit.dhcp.interfaces` (udhcpc).
There is no ssh daemon yet.

Turned off, because they are built on systemd units or pull in PAM and systemd libraries: avahi,
openssh, resolved, wireless, sudo, the setuid wrappers and nano (which pulls in `file`). The
closure is about 18 MiB (musl, busybox, util-linux-minimal for sfdisk, ncurses).

## Flash

`zephyr.bin` comes from an external esp-sdr build. Give it to `flash` or `flash-stick`, which then
copies it and puts the 0x2000 line into `flash.txt`:

```
nix-build machines/esp32s31-coreboard1/pkgs -A flash-stick --arg zephyrBin ./zephyr.bin
```

With the board in download mode:

```
esptool.py write_flash 0x2000 zephyr.bin 0x220000 result/fw_jump.bin \
  0x2A0000 result/Image 0xA1F000 result/linux.size
```

## USB gadget (CDC-NCM) with an NFS root

No stick and no SD card: the USB port is a CDC-NCM gadget, plugged into the HIL runner (the ROC,
`roc-rk3328-cc`), and the root is an NFS export of the runner (NFSv3 over TCP). The ROC side is the
zephyr-hil role option `roleConfig.zephyr-hil.usbNetworks.s31` (`roles/zephyr-hil/README.md`,
section 5; `machines/roc-rk3328-cc/roles.nix`): interface `s31` 10.31.0.1/24, export `/srv/s31`
owned by root:root 0755. Any other NixOS host can serve the export the same way if you prefer.

Three steps, the first two on a machine with Nix (the ROC has none):

```
nix-build machines/esp32s31-coreboard1/pkgs -A flash-ncm    # fw_jump.bin + Image (kernel-ncm), see Flash
nix-build machines/esp32s31-coreboard1/netroot-default.nix -A netroot
./result/bin/populate-netroot <local dir>                    # a normal user is enough
tar -C <local dir> --owner=0 --group=0 --numeric-owner -cf - . \
  | ssh nixos@roc-rk3328-cc.local 'sudo tar -C /srv/s31 --numeric-owner -xpf -'   # sudo asks for the password
```

**The OTG port is a Type-A with VBUS always on (TPS2051C EN is pulled up by R25). Never connect it to
a PC with a normal cable: two VBUS sources on one wire. Use a cable with the VBUS line cut (or a USB
data-only adapter).**

What `kernel-ncm` changes (`ncm-patches/0001-esp32s31-usb-gadget.patch`, config in `pkgs/default.nix`):

- PHY: the 15 kohm pull-downs on D+ and D- stay off in device mode (they are host mode only). The
  device tree sets `esp,device-mode` on the phy node; `phy_set_mode()` is implemented too, but dwc2
  never calls it, so the property is what counts.
- dwc2: the B-session valid override (GOTGCTL BVALOEN/BVALOVAL/VBVALOEN/VBVALOVAL) for this
  compatible, because the PHY has no VBUS sense input; `dr_mode = "peripheral"` and the device FIFO
  sizes (256 + 32 + 128 + 6 * 64 = 800 of 896 words) in `esp32s31_coreboard1.dts`.
- config: `USB_GADGET`, `USB_DWC2_PERIPHERAL` (no host side: no stick, no USB Ethernet adapter, and `USB`, `USB_STORAGE` and `SCSI` are off),
  `USB_G_NCM=y`, `IP_PNP`, `NFS_FS`, `NFS_V3`, `ROOT_NFS`. The build fails if one of them is not `y`.
- command line (built into the Image): `g_ncm.dev_addr=02:53:31:00:00:02` (board),
  `g_ncm.host_addr=02:53:31:00:00:01` (runner), `root=/dev/nfs nfsroot=10.31.0.1:/srv/s31,v3,tcp,nolock`,
  `ip=10.31.0.2::10.31.0.1:255.255.255.0:esp32s31:usb0:off rw rootwait`. The kernel configures `usb0`
  itself (the NixOS side has no DHCP then) and waits for the link: the runner has to be up and connected.

`netroot.nix` is the NixOS side: no slots, no update, no data partition, `/var` and `/tmp` plain
directories of the NFS root. `populate-netroot DIR` copies the closure into `DIR/nix/store`, makes
`DIR/sbin/init` and the empty directories.

Ownership: `populate-netroot` copies without ownership, so everything in `<local dir>` is owned by the
user who ran it (never run it with sudo). The `tar` above writes it as uid/gid 0 (`--owner=0
--group=0`) and the ROC extracts it with `--numeric-owner`, so the export is root-owned, like a
normal system. The board mounts it as root (`no_root_squash`). `netroot.nix` switches the `nixos`
user off and asserts that no enabled user has uid 1000; that only matters if a normal user fills
the export directly (files owned by uid 1000 would appear so on the board). The way in is the root
shell on the serial console. `populate-netroot` never removes old store paths: when the tree has
grown, empty `/srv/s31` and copy again.

The kernel has no USB host stack in this variant (no hub, no usb-storage, no SCSI, no USB Ethernet
adapters), which saves some RAM and Image size; how much is not measured yet. The default route is
the ROC (10.31.0.1, third field of `ip=`); it does not forward and there is no DNS: the board has
no `/etc/resolv.conf` content. If you want names on the board, run a resolver on the runner and put its
address into the NixOS configuration (`networking.nameservers`), it is optional.

## Status on hardware

Verified with the NFS root: the gadget enumerates on the ROC, `kernel-ncm` and `flash-ncm`, the
netroot, the NFS root with busybox-init, a root shell. `MemTotal` is about 11192 kB, about 6.9 MB
available.

Not tested on hardware:

- the USB stick / slot image (`kernel-stick`, `flash-stick`, `earlyCommands` with the slot nodes, mounting `root` and `data`)
- slot updates on the board with `bb-update` (the x86_64 model is `nixos/tests/busybox-init.nix -A update`, which uses fixed `/dev/vda1`, `/dev/vda2`)
- the stub kernel package in the toplevel (the Image that runs is the one in flash)
