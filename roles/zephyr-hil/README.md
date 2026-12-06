# Role zephyr-hil

The board becomes a Zephyr hardware-in-the-loop runner: plug the devices under test into its USB ports and use them remotely. Enable it per machine in `machines/<name>/roles.nix` (`{ roles = [ "zephyr-hil" ]; }`, set for the ROC-RK3328-CC) or in `nixos/custom.nix`.

Installed: openocd, probe-rs, dfu-util, stlink, picotool, esptool, picocom, tio, usbutils, uhubctl, usbip, ser2net, git, and Python with pyserial, pyusb, pyocd, west and the twister dependencies. udev rules give the group `plugdev` access to common probes and USB serial adapters (the user `nixos` is in `dialout` and `plugdev`). The image is immutable: only `/var` and `/home` are writable, so there is no nix and no `pip install` into the system.

All network services (usbipd, ser2net, GDB servers) listen on localhost only and are additionally limited by systemd (`IPAddressAllow=localhost`, `IPAddressDeny=any`) because the firewall is off. Reach them through SSH tunnels.

## Four ways to use it

### 1. USB/IP over SSH

Devices are exported by usbipd on the runner (port 3240, localhost). Select one on the runner:

```shell
ssh nixos@roc-rk3328-cc.local hil-usb list
ssh -t nixos@roc-rk3328-cc.local hil-usb bind 1-1.2     # unbind: hil-usb unbind 1-1.2
```

`bind` and `unbind` need sudo (with your password), hence `ssh -t`. A bound device cannot be used on the runner at the same time. To bind devices automatically, set `roleConfig.zephyr-hil.usbip.autoBind = [ "0483:374b" ];` (vid:pid).

On your PC, [`hil-attach.sh`](./hil-attach.sh) opens `ssh -L 3240:127.0.0.1:3240` and runs `sudo usbip attach -r 127.0.0.1 -b <busid>`:

```shell
./hil-attach.sh roc-rk3328-cc.local list
./hil-attach.sh roc-rk3328-cc.local attach 1-1.2
lsusb                                                # the device is now local
./hil-attach.sh roc-rk3328-cc.local detach 0         # port number from `sudo usbip port`; the tunnel closes with the last device
./hil-attach.sh roc-rk3328-cc.local close            # close the tunnel by hand
```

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

The runners run as dynamic users in the groups `dialout` and `plugdev` and have the tools above in their `PATH` (Forgejo: host executor). Use the label `zephyr-hil` in `runs-on` / `tags`. The GitHub runner and nodejs make the image noticeably larger; check `abImage.storeSlotSize` if you enable all three.
