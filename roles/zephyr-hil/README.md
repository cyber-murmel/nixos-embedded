# Role zephyr-hil

The board becomes a Zephyr hardware-in-the-loop runner: plug the devices under test into its USB ports and use them remotely. Enable it per machine in `machines/<name>/roles.nix` (`{ roles = [ "zephyr-hil" ]; }`, set for the ROC-RK3328-CC) or in `nixos/custom.nix`.

Installed: openocd, probe-rs, dfu-util, stlink, picotool, esptool, picocom, tio, usbutils, uhubctl, usbip, ser2net, git, and Python with pyserial, pyusb, pyocd, west and the twister dependencies. udev rules give the group `plugdev` access to common probes and USB serial adapters (the user `nixos` is in `dialout`, `plugdev` and `usbip`). The image is immutable: only `/var` and `/home` are writable, so there is no nix and no `pip install` into the system.

All network services (usbipd, ser2net, GDB servers) listen on localhost only and are additionally limited by systemd (`IPAddressAllow=localhost`, `IPAddressDeny=any`), because the firewall is off unless a USB network has NFS exports (section 5). Reach them through SSH tunnels.

## Four ways to use it

### 1. USB/IP over SSH

Devices are exported by usbipd on the runner (port 3240, localhost). Select one on the runner:

```shell
ssh nixos@roc-rk3328-cc.local hil-usb list
ssh nixos@roc-rk3328-cc.local hil-usb bind 1-1.2     # unbind: hil-usb unbind 1-1.2
```

`bind` and `unbind` need no sudo: the service `hil-usb-permissions` makes the usbip sysfs files (`/sys/bus/usb/drivers/usb/{bind,unbind}` and `/sys/bus/usb/drivers/usbip-host/{bind,unbind,rebind,match_busid}`) writable for the group `usbip`. The user `nixos` and the CI runners are in that group. Security note: every member of `usbip` (including every CI job) can unbind any USB device from its driver and export it through usbipd, including a USB network adapter or the USB storage the system runs from. The files are set at boot and again by a udev rule when the driver module is reloaded. A bound device cannot be used on the runner at the same time. To bind devices automatically, set `roleConfig.zephyr-hil.usbip.autoBind = [ "0483:374b" ];` (vid:pid; usbipd and this path run as root).

On your PC, [`hil-attach.sh`](./hil-attach.sh) opens `ssh -L 3240:127.0.0.1:3240` and runs `usbip attach -r 127.0.0.1 -b <busid>`. It uses sudo only for attach and detach and only if you are not set up without it: attach and detach run without sudo when `/sys/devices/platform/vhci_hcd.0/attach` (resp. `detach`) and `/run/vhci_hcd` are writable for you, otherwise with sudo. `list` and `usbip port` need no root.

```shell
./hil-attach.sh roc-rk3328-cc.local list
./hil-attach.sh roc-rk3328-cc.local attach 1-1.2
lsusb                                                # the device is now local
./hil-attach.sh roc-rk3328-cc.local detach 0         # port number from `usbip port`; the tunnel closes with the last device
./hil-attach.sh roc-rk3328-cc.local close            # close the tunnel by hand
```

Setup of the PC for use without sudo (any NixOS PC; adapt `youruser`). The kernel does not check capabilities in the vhci attach and detach files, so group write access is enough:

```nix
{ config, pkgs, ... }:
{
  environment.systemPackages = [ config.boot.kernelPackages.usbip ];
  boot.kernelModules = [ "vhci-hcd" ];
  users.groups.usbip = { };
  users.users.youruser.extraGroups = [ "usbip" ];
  # also runs at coldplug, so it covers the boot and a module reload; a sudo
  # `usbip detach` removes /run/vhci_hcd, the next add event or tmpfiles creates it again
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="platform", KERNEL=="vhci_hcd.*", RUN+="${pkgs.writeShellScript "vhci-permissions" ''
      ${pkgs.coreutils}/bin/chgrp usbip /sys/devices/platform/$1/attach /sys/devices/platform/$1/detach
      ${pkgs.coreutils}/bin/chmod 0220 /sys/devices/platform/$1/attach /sys/devices/platform/$1/detach
      ${pkgs.coreutils}/bin/install -d -m 0775 -o root -g usbip /run/vhci_hcd
    ''} %k"
  '';
}
```

Without such a setup (or on another distribution) the script asks for sudo and needs `vhci-hcd` (`sudo modprobe vhci-hcd` is run when the module is not loaded).

### 2. The tools on the runner

```shell
ssh nixos@roc-rk3328-cc.local
lsusb; probe-rs list; openocd -f interface/stlink.cfg -f target/stm32f4x.cfg
```

### 3. Serial and GDB ports through SSH tunnels

```nix
roleConfig.zephyr-hil = {
  serialPorts.dut = {
    device = "/dev/serial/by-id/usb-STMicroelectronics_STM32_STLink_0669-if02";
    port = 4000;   # raw TCP; RFC2217 on 4001
    baud = 115200;
  };
  gdbServers.dut = {
    tool = "openocd";   # or "pyocd"
    args = [ "-f" "interface/stlink.cfg" "-f" "target/stm32f4x.cfg" ];
    port = 3333;
  };
};
```

On the PC:

```shell
ssh -L 4000:127.0.0.1:4000 -L 4001:127.0.0.1:4001 -L 3333:127.0.0.1:3333 nixos@roc-rk3328-cc.local
nc 127.0.0.1 4000                                       # raw TCP
python -m serial.tools.miniterm rfc2217://127.0.0.1:4001
twister --device-testing --device-serial-pty "nc 127.0.0.1 4000" ...
gdb -ex 'target extended-remote 127.0.0.1:3333' zephyr.elf
```

### 4. Self-hosted CI runners

Each runner is off by default. The image is built from a public, immutable store, so it contains no token: enable the runner, build and flash, then put the token on the device (only `/var` is writable):

```shell
ssh nixos@roc-rk3328-cc.local
sudo install -d -m 0700 /var/lib/hil-ci
echo -n 'TOKEN' | sudo tee /var/lib/hil-ci/github-token >/dev/null
sudo systemctl restart github-runner-hil
```

| Option | Service | Token file (default) | Content |
| --- | --- | --- | --- |
| `ci.github` (`url`, `extraLabels`) | `github-runner-hil` | `/var/lib/hil-ci/github-token` | PAT or registration token, one line without newline |
| `ci.forgejo` (`url`, default Codeberg, `labels` default `zephyr-hil:host`) | `gitea-runner-hil` | `/var/lib/hil-ci/forgejo-token` | `TOKEN=<registration token>` |
| `ci.gitlab` | `gitlab-runner` | `/var/lib/hil-ci/gitlab-token` | `CI_SERVER_URL=<url>` and `CI_SERVER_TOKEN=glrt-...` (runner authentication token, one per line); the runner registers again when the file content changes |

The runners run as dynamic users in the groups `dialout`, `plugdev` and `usbip` and have the tools above in their `PATH` (Forgejo: host executor). Use the label `zephyr-hil` in `runs-on` / `tags`. The GitHub runner and nodejs make the image noticeably larger; check `abImage.storeSlotSize` if you enable all three.

### 5. USB networks and NFS root

`roleConfig.zephyr-hil.usbNetworks.<name>` (off by default) sets up the host side of a USB Ethernet gadget (CDC-NCM) of a device under test: `mac` is the MAC of the host interface, which is renamed to `<name>`; `address` (CIDR) is applied by systemd-networkd every time the interface appears, so it survives the device resetting, and boot does not wait for it. `nfsExports` (strings for `/etc/exports` or `{ path, clients, options }`) starts the kernel NFS server, NFSv3 over TCP only, creates the directories (root owned) and turns the firewall on, trusting only the interfaces that have exports (rpcbind 111, mountd, nfsd 2049), because these services listen on all addresses. SSH and mDNS stay open as their modules declare. Nothing is opened on other interfaces, and the other role services stay on localhost.

```nix
roleConfig.zephyr-hil.usbNetworks.s31 = {
  mac = "02:53:31:00:00:01";
  address = "10.31.0.1/24";
  nfsExports = [ "/srv/s31 10.31.0.2(rw,no_root_squash,no_subtree_check,insecure)" ];
};
```

The device mounts it with `nfsroot=10.31.0.1:/srv/s31,v3,tcp,nolock`. `/srv` is on the writable `/` partition of the board.
