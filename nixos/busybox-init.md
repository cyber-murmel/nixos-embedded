# Design: busybox as PID 1 (nixos/busybox-init.nix)

Status: implemented (busybox-init.nix, tests/busybox-init.nix). Used by the ESP32-S31 CoreBoard-1 (running
on hardware, NFS root) and the Luckfox Pico Mini. Written 2026-12-06.
Consumers: ESP32-S31 CoreBoard-1 (rv32ima soft-float musl, about 11 MB RAM, no initrd,
root and store in one ext4 per A/B slot) and Luckfox Pico Mini (armv7, 64 MiB, scripted busybox
initrd mounts a squashfs store slot, systemd-boot/UKI, A/B with `busyboxInit.update` and bb-update
on the slots of machines/common/ab-image.nix).
Board neutral: the module assumes no libc, no initrd, no particular partition layout.

Facts below were checked in the pinned nixpkgs (`nix-instantiate --eval -E 'import ./nixpkgs.nix'`,
release 26.05) unless marked **[unverified]**.

## 1. Integration: on top of the normal NixOS evaluation

Decision: keep the NixOS module system as it is (ab-image.nix, sd-image.nix, users, fileSystems,
environment.etc, boot.kernelParams, UKI all keep working) and replace only the pieces that start
systemd. A not-os style own module set (lib.evalModules with a handful of upstream modules) was
rejected: ab-image.nix uses `image.repart`, `boot.uki`, `system.image`, `systemd.sysupdate`,
`fileSystems`, and the Luckfox depends on the whole eval. not-os (github.com/cleverca22/not-os,
read 2026-12-06) shows the cost of the other road: it carries its own base.nix, stage-1.nix,
stage-2.nix, runit.nix, system-path.nix and `systemd-compat.nix` (a shim for the systemd options
that upstream modules still set), and it defines runit services by writing
`environment.etc."service/<name>/run"` entries. We reuse its good ideas (runsvdir over
`/etc/service`-like tree, a `systemd-compat` stub) without forking the module set.

### What was tested (eval only, x86_64, scratch config; not committed)

A config with `boot.initrd.systemd.enable = false`, `boot.initrd.enable = false`,
`system.build.bootStage2 = mkForce <busybox sh script with @systemConfig@>`,
`services.userborn = { enable = true; static = true; }`, `users.mutableUsers = false`, and a stub
`systemd.package` evaluates to a `system.build.toplevel` drv. Without the stub, evaluation of the
stock systemd package works too (the systemd modules do not need systemd to be absent), but see
the closure section: the real package would be built and be in the closure. The build of that
scratch toplevel was queued behind other builds and cancelled; the closure facts below are
therefore from reading the modules, and the implementation must confirm them with `nix-store -qR`
(item 7, closure check).

### What replaces `exec systemd`

top-level.nix has two branches: with `boot.initrd.systemd.enable` (and initrd enabled) `$out/init`
is a copy of the systemd binary; otherwise `$out/init` is `config.system.build.bootStage2` with
`@systemConfig@` substituted. We take the second branch:

- `boot.initrd.systemd.enable = mkForce false` (appliance.nix and perlless.nix set it to
  `mkDefault true`, so mkForce is needed). With the Luckfox scripted initrd this is already so.
  S31 additionally has `boot.initrd.enable = false`.
- `system.build.bootStage2 = mkForce <our init>`: a script with `#!${busybox}/bin/sh` that
  contains the literal `@systemConfig@` (toplevel substitutes it). The kernel (S31) or the
  scripted initrd (`init=` on the cmdline, which UKI cmdlines already carry) runs `$toplevel/init`.
  Our init does the early boot in the shell that is PID 1 and ends with
  `exec ${busybox}/bin/busybox init` (busybox init is the same binary, so PID 1 stays a shell
  until the exec, which is fine). The scripted initrd keeps working unchanged: its stage 1 ends with
  `exec $stage2Init`.
- `boot.systemdExecutable`, `boot.postBootCommands` etc. stay as options; we honour
  `boot.postBootCommands` (run with ash, document that bashisms are not allowed) and
  `boot.nixStoreMountOpts`.

### Closure: keep systemd and the activation script out

Sources of systemd and perl/bash in the toplevel closure and the measure against each:

1. `ln -s "$systemd" $out/systemd` in top-level.nix, where `systemd = config.systemd.package`.
   This is an unconditional reference, and it is also a build dependency, so on musl rv32 (S31) a
   real systemd would have to build (it does not). Measure: `systemd.package = mkForce <stub>`.
   The stub is `pkgs.runCommand "busyboxinit-no-systemd" { passthru = pkgs.systemd.passthru; } ...`.
   Copying the real passthru is needed because modules read `systemd.package.withTpm2Units`,
   `.interfaceVersion`, `.kbd` (verified: a stub with only `interfaceVersion` fails evaluation with
   `attribute 'withTpm2Units' missing`, then `attribute 'kbd' missing`; with the full passthru the
   toplevel drv evaluates). Passthru values are lazy, so they cost nothing unless a string
   interpolates them into something that is built.
2. `ln -s ${config.system.build.etc}/etc $out/etc` and the systemd unit tree. `system.build.etc`
   contains every `environment.etc` entry, including `systemd/system` (built from all
   `systemd.services`, copying upstream units from `${systemd}/example/...`, which the stub does not
   have), `pam.d/*`, `udev/*`, `dbus-1`. Measure: we `mkForce` `system.build.etc` with our own
   derivation (section 2) built from `environment.etc` filtered by an exclude list
   (`busyboxInit.etc.exclude`, default `[ "systemd" "pam.d" "udev" "dbus-1" "security" ]`).
   The result keeps the same layout (`$out/etc/<target>` symlinks plus `.mode`, `.uid`, `.gid`
   files) and `passthru.targets`, because uki.nix reads `system.build.etc/etc/os-release` and
   tmpfiles.nix reads `system.build.etc.passthru.targets`. Because nothing forces
   `systemd.services`, the unit generation is never evaluated and never built.
3. `$out/activate` and `$out/dry-activate`: built with `writeShellApplication`; they pull bash,
   coreutils, findutils, getent, glibc, shadow and util-linux into the closure.
   Measure: `system.activatable = false` (documented option, drops both files; nothing else uses
   them for us). Also `system.switch.enable = mkDefault false` (appliance profile already does).
4. `system.etc.overlay.enable` needs the systemd initrd (assertion): `mkForce false` (the Luckfox
   already does).
5. Modules that switch themselves on and add packages: `systemd.nix` sets
   `services.dbus.enable = true` (mkForce false), `services.udev.enable` (mkForce false),
   `security.pam` services (excluded through etc), `systemd.oomd`, `systemd.coredump`
   (mkDefault false). `minification.nix` lists `config.systemd.package` in `systemPackages`; with
   the stub that is an empty path, but the line should become
   `lib.optional (!config.busyboxInit.enable) config.systemd.package` so that `updatectl` is not
   advertised. That is a one-line change in a file this design does not otherwise touch.
6. Guard: `system.forbiddenDependenciesRegexes = [ "perl" "systemd-[0-9]" "bash-interactive" ]`
   (the stub name does not match). The perlless profile's `[ "perl" ]` must be preserved, but the
   Luckfox hardware-configuration.nix resets it with mkForce `[ ]`; the busybox-init module sets
   it with `mkOverride 40` once the Luckfox no longer needs the scripted-initrd workaround.
   **[unverified]** whether anything else (e.g. the kernel's `modules-shrunk`, firmware) mentions
   perl; the closure check in the test (item 7) decides.

Expected closure with the above: kernel, kernel-modules, firmware if any, busybox, the module's
scripts, `etc`, `sw` (system.path with busybox and extra packages), the user's service packages.
No systemd, perl, bash, util-linux, shadow.

### Side effects that must be documented

- Every NixOS service module based on `systemd.services` is inert (openssh, avahi, resolved,
  timesyncd, networkd). nixos/configuration.nix enables avahi and openssh for the systemd boards;
  a busybox-init board sets `services.avahi.enable = mkForce false` etc. in its `roles.nix`.
  The module adds a warning listing enabled `systemd.services` it ignores (evaluates only
  `attrNames` of enabled services; cheap).
- `security.wrappers`, polkit, sudo (setuid wrappers are created by a systemd unit) are not
  supported in v1. busybox `login`/getty run as root and do not need setuid. `su` and `passwd`
  would; out of scope.
- `system.activationScripts.*` are never run. The ones that matter are re-done natively:
  specialfs (mounts), binsh (`/bin/sh`), usrbinenv (`/usr/bin/env`), etc, users (static, below),
  hostname, wrappers (no). Modules of other authors that add activation snippets are ignored;
  the module warns if `system.activationScripts` has snippets beyond a known list.
- The scripted initrd is deprecated in 26.05 and removed in 26.11 (comment in the Luckfox
  hardware-configuration.nix). When nixpkgs drops it, the Luckfox needs its own initrd. Plan:
  phase 2 of this module provides `busyboxInit.initrd.enable`, a ~60 line busybox ash stage 1 (load
  modules, wait for partlabel, mount store slot from `store=` on the cmdline, `switch_root`),
  built with `makeInitrdNG`. The S31 does not need it. Not part of v1.

## 2. Perl-free activation

### /etc: one store dir, linked at boot by a shell stage

`system.build.etc` (ours, section 1.2) is the directory of symlinks that etc.nix already builds.
Boot work is reduced to a generated manifest, read by a ash loop. At eval time the module writes
`etc.manifest` (in the toplevel as `$out/busybox-init/etc.manifest`), one line per target:

    link <target>                       # ln -sfn /etc/static/<target> /etc/<target>
    copy <target> <mode> <user> <group> # cp -L, chmod, chown (entries with a mode)

Boot stage:

1. `ln -sfn $systemConfig/etc /etc/static`; `mkdir -p` parents.
2. Remove the previous links: `/etc/.busybox-init-clean` lists what the last boot created; delete
   entries that are symlinks into `/etc/static` (replaces the `.clean` handling of setup-etc.pl).
3. `passwd`, `group`, `shadow` first, then the rest of the manifest. Unmanaged files in /etc
   (dropbear host keys, `/etc/machine-id` from an oneshot) are left alone; a pre-existing regular
   file at a `link` target is replaced and a line is logged (the appliance is immutable;
   persistent files belong in /var/lib).
4. Special links: `/etc/mtab -> /proc/mounts`, `/etc/resolv.conf -> /run/resolv.conf` (udhcpc's
   default script writes there), `/etc/localtime` is an etc entry when `time.timeZone` is set.
5. Cost: one `ln` per target (about 40 targets), no perl. If `/etc` is on a read-only root,
   `busyboxInit.etc.tmpfs = true` (default false) mounts a tmpfs on /etc first and rebuilds it on
   every boot (about 100 KiB). S31 and Luckfox have rw ext4 roots, so default false.

Alternative rejected: `system.etc.overlay` (erofs + overlayfs) needs the systemd initrd, overlayfs
and erofs in a trimmed kernel; the link approach needs nothing from the kernel.

### Users and groups: userborn in static mode, evaluated at build time

nixpkgs already has this: `services.userborn.static = true` runs the userborn binary during the
build (`userbornStaticFiles`) and puts `passwd`, `group`, `shadow` (mode 0000 for shadow) into
`environment.etc`; no service, no perl, no activation script. The module sets

- `services.userborn = { enable = true; static = true; package = mkDefault pkgs.buildPackages.userborn; }`
  (the build-platform package, so cross builds run it natively; the default `pkgs.userborn` would
  be the target one and would not run in a cross build),
- `users.mutableUsers = false` (assertion), `system.switch.enable = mkDefault false`
  (userborn asserts this), no `hashedPasswordFile` (build-time only; assertion).

Caveats, stated by nixpkgs and inherited: uids and gids that are not set explicitly are allocated
at build time and may change between versions; the config is for fully static ids. The module adds
an assertion that every enabled user has an explicit `uid` and every group an explicit `gid`
(except the ones in `ids.uids` which NixOS pins), with an escape hatch
`busyboxInit.allowDynamicIds` (default false). `initialPassword = "nixos"` in configuration.nix is
hashed by userborn at build time (sha512crypt is supported by busybox login on glibc and musl;
**[unverified]** on the S31 musl busybox, test with a login in the QEMU test with
`pkgsMusl`).

Home directories, which userborn creates through `systemd.tmpfiles`, come from the module's own
`busyboxInit.dirs` (a tmpfiles-lite: `{ path = { mode; user; group; }; }`), pre-filled from
`users.users.*.createHome`. Done once per boot after /etc, before the oneshots.

The `systemd.tmpfiles.rules` NixOS modules add (e.g. /var/empty, /tmp) are not run; the module
adds the common ones to `busyboxInit.dirs` (`/var/empty`, `/var/log`, `/var/lib`, `/tmp` 1777,
`/root` 0700) and bind/symlinks `/var/run -> /run`.

## 3. Option interface

All options under `busyboxInit` (top-level, so that no NixOS `services.*` namespace is overloaded
and the systemd modules of nixpkgs stay untouched). File layout:

    nixos/busybox-init.nix          options, eval-time generation
    nixos/busybox-init/init.sh      stage 2 shell script (replaceVars, ash -n checked at build)
    nixos/busybox-init/update.sh    updater (section 5)
    nixos/busybox-init/mdev.sh      hotplug script (disk links, firmware)
    nixos/tests/busybox-init.nix    section 7

Compact reference (type, default):

    busyboxInit.enable                bool, false. Everything below only applies when true.
    busyboxInit.package               package, pkgs.busybox. Must provide init, runsvdir, runsv, sv,
                                      chpst, syslogd, klogd, logread, logger, mdev, getty, login,
                                      udhcpc, mount, umount, swapon, swapoff, modprobe, switch_root.
                                      pkgs.busybox's defconfig has all of them. Override with
                                      .override { enableStatic = true; } or extraConfig to trim.
    busyboxInit.hostname              str, config.networking.hostName
    busyboxInit.console.device        nullOr str, last console= of boot.kernelParams (without
                                      ",115200n8"), null if none
    busyboxInit.console.baud          int, parsed from that console=, else 115200
    busyboxInit.console.login         enum [ "login" "shell" "none" ], "login"
                                      ("shell": `-/bin/sh` without authentication, for bring-up)
    busyboxInit.gettys                listOf { tty, baud, term, login }, [ ] extra ttys
                                      (derived from console and merged)
    busyboxInit.syslog.enable         bool, true
    busyboxInit.syslog.bufferKiB      int, 64 (S31: 16). Shared memory ring, read with `logread`.
    busyboxInit.syslog.klogd          bool, true (kernel messages into the ring)
    busyboxInit.syslog.file           nullOr path, null. Optional persistent log, off by default
                                      (flash wear).
    busyboxInit.syslog.remote         nullOr str, null. host:port, `syslogd -R`.
    busyboxInit.devices.hotplug       bool, true. devtmpfs is always used; true also runs
                                      `mdev -s` at boot and sets /proc/sys/kernel/hotplug to mdev.
    busyboxInit.devices.diskLinks     bool, true. Creates /dev/disk/by-partlabel/* (from PARTNAME in
                                      /sys/class/block/*/uevent) and /dev/disk/by-label/* (blkid),
                                      at boot and from the mdev hotplug script.
    busyboxInit.mdevRules             lines, "". Appended to /etc/mdev.conf.
    busyboxInit.dirs.<path>           attrsOf { mode = "0755"; user = "root"; group = "root"; }
    busyboxInit.tmp.size              str, "1M" on tmpfs /tmp (with `/run` 25% of RAM, max 4M)
    busyboxInit.etc.exclude           listOf str, see 1.2
    busyboxInit.etc.tmpfs             bool, false
    busyboxInit.kernelModules         (uses boot.kernelModules, loaded by modprobe -a)
    busyboxInit.sysctl                (uses boot.kernel.sysctl, written to /proc/sys)
    busyboxInit.earlyCommands         lines, "". After the mounts, before /etc (e.g. growing, S31).
    busyboxInit.emergencyShell        bool, true. A failed root or store mount drops to `sh` on the
                                      console instead of a panic.
    busyboxInit.swap                  derived from swapDevices (section 4).
    busyboxInit.update.*              section 5.
    busyboxInit.services.<name>       attrsOf submodule, { }, see below.

Service submodule:

    enable        bool, true
    type          enum [ "respawn" "oneshot" ], "respawn"
    script        lines (required). respawn: the foreground daemon, must `exec` it, runs under runsv.
                  oneshot: run once at boot, in order, to completion.
    path          listOf package, [ ]  -> PATH of the script is those bin dirs plus busybox
    environment   attrsOf str, { }
    user          nullOr str, null  (respawn: `exec chpst -u user:group`; oneshot: `su`-less, via chpst)
    group         nullOr str, null
    after         listOf str, [ ]  names of oneshots to run before this one (type oneshot) or
                  that must have completed before the daemon starts (type respawn)
    stage         enum [ "early" "late" ], "early". oneshot only. "early" runs in `::sysinit`
                  before the daemons start, "late" runs `::once` after runsvdir started (use for
                  things that need the network or a running daemon, e.g. NTP step).
    preStart      lines, "". respawn: run by the same run script before exec of script
    stop          lines, "". oneshot: run at shutdown in reverse oneshot order, before processes are
                  killed (`::shutdown`). respawn: `finish` script of runsv.
    log           enum [ "syslog" "console" "none" ], "syslog" (runit log service: `log/run` is
                  `exec logger -t <name> -p daemon.info`; "console" leaves the output on the tty)
    restartDelay  int seconds, 1 (respawn: `sleep` in `finish`)
    description   str, "" (only for warnings and the status helper)

Generated artefacts, all in the toplevel, none depend on the shell at eval time:

- `$out/busybox-init/services/<name>/run` (+ `finish`, `log/run`, and the dangling symlink
  `supervise -> /run/supervise/<name>` and `log/supervise -> /run/supervise/<name>.log`, since the
  store is read only; runsv follows a symlinked supervise dir). At boot: `ln -sfn` each into
  `/run/service/`, `runsvdir -P /run/service`.
- `$out/busybox-init/oneshots`: `lib.toposort` over `after` of all enabled oneshots, stage
  early and late separately; a cycle is an eval error (assertion message names the cycle);
  `after` naming a respawn service is an assertion error (v1 has no daemon-readiness ordering;
  daemons that need another daemon retry, the runit idiom, or use a `sv check` loop in `preStart`).
  Each oneshot is one file; the runner script is
  `for f in ...; do echo "[init] $name"; sh "$f" || echo "[init] $name failed ($?)" ; done`.
  A failed oneshot does not stop the boot; `busyboxInit.services.<n>.fatal` is not offered, a later
  `after` target can test a marker file written on success: each oneshot touches
  `/run/init/done/<name>` on exit 0 and its dependents skip when a dependency has no marker.
- `/etc/inittab` (environment.etc entry):

      ::sysinit:/run/current-system/busybox-init/run-oneshots early
      ::respawn:/run/current-system/sw/bin/runsvdir -P /run/service
      ::once:/run/current-system/busybox-init/run-oneshots late
      ttyS0::respawn:/sbin/getty -L ttyS0 115200 vt100     (or ::respawn:-/bin/sh)
      ::ctrlaltdel:/bin/reboot
      ::shutdown:/run/current-system/busybox-init/stop
      ::restart:/sbin/init

  Syslog is a service like any other (`syslogd -n -C<kib>` as respawn, `klogd -n`), defined by the
  module itself with `log = "none"` so that it does not log into itself. It is started first by
  being a respawn service in the same runsvdir (runsvdir starts all in parallel; messages before
  syslogd is up are on the console).

How other modules add services (inert unless busybox-init is on, so they are safe in shared
roles/ files):

    # roles/dropbear.nix (shape)
    { config, lib, pkgs, ... }:
    lib.mkIf config.busyboxInit.enable {
      busyboxInit.services.dropbear-keys = {
        type = "oneshot";
        path = [ pkgs.dropbear ];
        script = ''
          mkdir -p /var/lib/dropbear
          [ -s /var/lib/dropbear/ed25519 ] || dropbearkey -t ed25519 -f /var/lib/dropbear/ed25519
        '';
      };
      busyboxInit.services.dropbear = {
        after = [ "dropbear-keys" ];
        path = [ pkgs.dropbear ];
        script = "exec dropbear -F -E -s -r /var/lib/dropbear/ed25519 -p 22";
      };
    }

    # Luckfox: replaces the TEMPORARY grow-root-fs unit in sd-image.nix
    busyboxInit.services.grow-root = {
      type = "oneshot";
      path = [ pkgs.util-linux pkgs.e2fsprogs ];   # sfdisk, resize2fs (not in busybox)
      script = ''
        dev=$(readlink -f /dev/disk/by-partlabel/root)
        disk=/dev/$(basename "$(readlink -f /sys/class/block/$(basename $dev)/..)")
        num=$(cat /sys/class/block/$(basename $dev)/partition)
        # idempotent: grow only when free space follows the partition
        echo ", +" | sfdisk --no-reread -N "$num" "$disk" && partx -u "$disk" 2>/dev/null
        resize2fs "$dev"
      '';
    };

  Notes on the example: `/dev/disk/by-partlabel/root` exists at that point because
  `devices.diskLinks` runs before the oneshots; `sfdisk -N` with "+" only changes the size when
  there is room, and resize2fs on a full-size fs is a no-op, so rerunning each boot is harmless
  (what the TEMPORARY unit does today). `partx` is in util-linux. sfdisk may refuse to write while
  the root partition is mounted: use `--no-reread` and let the kernel pick up the new size through
  `partx -u` or `blockdev --rereadpt` (fails when busy), then resize2fs online. **[unverified]**
  on the Luckfox kernel; the Luckfox session owns that detail.

DHCP: `busyboxInit.dhcp.interfaces` (see the DHCP section). Other networking is left to
services.
`busyboxInit.interfaces` (loopback up) is done by init.sh: `ip link set lo up` (always) and
`networking.hostName` into `/proc/sys/kernel/hostname`.

### DHCP

`busyboxInit.dhcp.interfaces` (default `[ ]`) lists interfaces that get an address by DHCP. Each
becomes the respawn service `udhcpc-<name>`: it waits until the interface exists (USB adapters),
brings it up and runs `udhcpc -f` with a script that sets address, default route and
`/run/resolv.conf` (`/etc/resolv.conf` is a link to it, so it is writable). Only IPv4.

`update.mkSlotImage` also takes `sizeMiB` (an image of exactly that size, so that a bigger later
system still fits; the build fails with less than `minFreeMiB`, default 32, free).

### Shutdown

busybox init: SIGTERM = reboot, SIGUSR1 = halt, SIGUSR2 = poweroff; the `reboot`, `halt`, `poweroff`
applets send those to PID 1, so they only work when PID 1 is busybox init (it is). The order is
`::shutdown:` entries in file order (waited), then SIGTERM to all, a pause, SIGKILL, `sync`, the
reboot(2) call. The module's `stop` script (one inittab entry) does:

1. `sv -w 5 force-stop /run/service/*` and `sv exit` (daemons with `finish`),
2. `stop` hooks of oneshots in reverse oneshot order,
3. `swapoff -a`, `sync`, `umount -a -r` (busybox only does this itself when there is *no*
   inittab, so we must do it; **[unverified]** in the busybox version of the pin: the test checks
   the log for "Power down" and that the root ext4 is clean, see 7).

`/etc/inittab`'s `::ctrlaltdel:` runs `reboot`.

## 4. Mount handling

NixOS `fileSystems` is the single source. The module generates `$out/busybox-init/mounts`,
one line per mount: `<device> <mountpoint> <fstype> <options> <flags>`, sorted by mountpoint
depth then name (fstab ordering of bind mounts across the same path is not supported in v1; an
assertion rejects `fileSystems.*.depends` that the depth sort does not satisfy), `neededForBoot`
and `noCheck`, `nofail` kept in the flags column, options filtered: every option beginning with
`x-` (x-systemd.*, x-initrd.mount) is dropped, because busybox mount would pass them to the kernel
as data. `autoResize` and `formatOptions` are ignored (growing is a oneshot, `grow-root` above).

Boot sequence in init.sh, in this order:

1. Mount `/proc`, `/sys` only if `[ -e /proc/1 ]` is false; `/dev` as devtmpfs if `/dev/null` is
   missing; `/run` (tmpfs, `mode=0755,size=...`) if not a mountpoint. A scripted initrd moves its
   mounts here, so everything is conditional on `mountpoint -q`. `/dev/pts`, `/dev/shm`,
   `/dev/mqueue` are added by `boot.specialFileSystems`-equivalent lines in the manifest.
2. `mount -o remount,rw /` if it is mounted ro (S31: the kernel mounts root `ro` unless the
   cmdline has `rw`).
3. For every line of `mounts`: skip when `mountpoint -q` (the initrd or kernel already did it,
   this is how the Luckfox `/` and `/nix/store` are respected); resolve the device:
   `/dev/disk/by-partlabel/X` via the diskLinks step (run before this loop, with a bounded wait
   `busyboxInit.mountTimeout = 10` s for USB mass storage on S31, polling with `mdev -s`),
   `LABEL=`/`UUID=` by busybox mount itself; mkdir the mountpoint, `mount -t type -o opts dev mp`;
   on failure `nofail` entries continue, others call the emergency shell.
4. `/nix/store` options from `boot.nixStoreMountOpts` (ro,nodev,nosuid): bind mount and remount
   only when the current options lack one (same logic as stage-2-init.sh, ash version).
5. `/boot` (the ESP, `fileSystems."/boot"` in ab-image.nix) is mounted `nofail`-like
   only when `busyboxInit.update.enable` (the updater needs it for UKIs) and noauto otherwise;
   a vfat ESP with umask 0077 stays unmounted on boards that do not update the UKI.
6. Swap: `swapDevices` (device, priority, size for files is not supported: assertion; use
   partitions or `zramSwap`). Generated lines `swapon -p <prio> <dev>`; `zramSwap.enable` is a
   systemd service (zram-generator or `zram-init`), so the module provides
   `busyboxInit.zram = { enable; algorithm; sizeMiB }` as a small oneshot (`modprobe zram`, write
   `/sys/block/zram0/{comp_algorithm,disksize}`, `mkswap`, `swapon`) because the Luckfox
   hardware config uses `zramSwap` (lz4, 25%). The oneshot is automatically derived from
   `zramSwap.*` (algorithm, memoryPercent) when busyboxInit is enabled, so the board file does not
   change. `mkswap` is a busybox applet.

## 5. Updates without systemd-sysupdate

### What the existing package looks like (ab-image.nix)

`system.build.sysupdate-package` is a directory `updates/<system.image.id>/` with
`<id>_<version>.nix-store.raw.zst`, `<uki name>_<version>.efi` and `SHA256SUMS` (written by
`sha256sum *`, no signature, `Transfer.Verify = "no"`). Slots: GPT partitions labelled
`nix-store_<version>` or `_empty` (partition slots) or files in `/slots` (file slots);
`InstancesMax = 2`, the oldest is overwritten; UKIs in `/boot/EFI/Linux`, newest wins in
systemd-boot. serve-updates.sh serves `updates/`. The new updater keeps this layout, so the
Luckfox needs no change to the package and the same server serves both.

### Updater: `busyboxInit.update` and `update.sh`

A POSIX/ash script, `/run/current-system/sw/bin/bb-update` (installed in `system.path`), with a
pluggable copy step. No systemd, no `updatectl`. Needs `wget` (busybox), `sha256sum` (busybox),
a decompressor, and for partitions `sfdisk` (util-linux, only for the relabel step).
busybox has no zstd applet; the package is zstd compressed. Therefore
`update.decompressor` (package, default `pkgs.zstd`, ~1 MiB on musl, reused from the build) and a
fallback `update.compression = "zstd"|"xz"|"gzip"` which only changes the package builder
(S31 can choose gzip/xz, handled by busybox). Default "zstd" to stay identical to the sysupdate
package.

Options:

    busyboxInit.update.enable         bool, false
    busyboxInit.update.url            str, config.abImage.updateUrl when it exists (ab-image),
                                      else required
    busyboxInit.update.auto           bool, false (config.abImage.autoUpdate when present): a
                                      respawn service `bb-update` runs `bb-update install` every
                                      `interval` seconds (after 60 s); reboot is not
                                      automatic: `update.reboot = false` (true: `reboot` after a
                                      successful install, as `systemd.sysupdate.reboot` does)
    busyboxInit.update.interval       int, 21600
    busyboxInit.update.slots          listOf str: stable names of the slot devices, e.g.
                                      [ "/dev/disk/by-partlabel/slot-a" "/dev/disk/by-partlabel/slot-b" ]
                                      (Luckfox: derived from ab-image: the two store partitions are
                                      found by the label pattern, see backend)
    busyboxInit.update.currentFrom    str, "/": the mountpoint whose source device identifies the
                                      active slot ("/" on S31, "/nix/store" on Luckfox)
    busyboxInit.update.image          str, "${id}_@v.nix-store.raw" (pattern as in sysupdate;
                                      S31 overrides, e.g. "${id}_@v.slot.ext4")
    busyboxInit.update.backend        enum [ "image" "custom" ], "image"
    busyboxInit.update.uki.enable     bool, false (Luckfox: true). Install `<uki name>_@v.efi` to
                                      `espMount/EFI/Linux`; after an install keep only the
                                      UKI of the running version and the new one (if the running
                                     UKI is missing: the newest other one, as fallback).
    busyboxInit.update.uki.espMount   str, "/boot"
    busyboxInit.update.activate       lines: shell run after the image is written and verified,
                                      env: SLOT_DEV, NEW_VERSION, OLD_DEV, OLD_VERSION; helper
                                      `relabel <dev> <label>` (sfdisk --part-label). Default: noop
    busyboxInit.update.write          lines: replaces the copy step (backend custom), reads the
                                      decompressed image on stdin, env SLOT_DEV
    busyboxInit.update.verify         bool, true (SHA256SUMS of the package, nothing signed yet,
                                      same state as ab-image.nix; the signing task applies to both)

Flow of `bb-update`:

1. `wget -qO- $url/SHA256SUMS`; select `image` pattern, take the highest version (`sort -V`);
   compare with the running version (`IMAGE_VERSION` in `/etc/os-release`, from
   `system.image.version`). Equal or lower: exit 0.
2. Pick the inactive slot: the current slot is the realpath of the source of `currentFrom` in
   `/proc/mounts`, intersected with the realpaths of `update.slots`; the other is the target.
   Refuse if the target is mounted. Refuse when fewer than two slots exist (single slot image).
3. Download: `wget -qO- $url/$file | tee >(sha256sum) | zstd -d | dd of=$SLOT_DEV bs=1M conv=fsync`
   (ash has no `>( )`: the script uses a fifo: `mkfifo /run/update.fifo`, hash on the compressed
   stream through `tee` into the fifo; memory use is a few buffers, nothing is held in RAM, which
   matters on S31). The hash is checked against `SHA256SUMS` after the copy and, on mismatch,
   the slot is wiped (first MiB) so that it can never be selected by label.
4. If `uki.enable`: download the UKI to `espMount/EFI/Linux/<name>_<v>.efi.tmp`, verify, `mv`
   (it is removed again when `activate` fails); after a successful `activate` all other UKIs
   are deleted: only the running version's and `NEW_VERSION`'s stay. If the running version's UKI
   is missing, the newest other one (`sort -V`) stays as a fallback.
5. `update.activate` (a file run with `sh -e`, helpers sourced from update-lib.sh). The marker
   `/run/bb-update.installed` (the new version) is written before the hook runs. It is removed
   again when the hook fails and the partition table is unchanged. While it exists `check` prints
   nothing and `install` refuses with exit 3 ("update pending until reboot"): the new slot is
   already selected, and a second install would overwrite it and swap the labels back
   (`update.auto` runs every `interval`). Beyond the marker (a lost /run), `pick_slots` refuses a
   target whose name on disk equals the boot time name of the running slot (PARTNAME in sysfs,
   stale by design): that slot boots next. Also exit 3.

Variants (the same script, different options; they live in the board modules, not in
busybox-init.nix; the module only provides defaults for the Luckfox through ab-image detection):

- S31: `update.slots = [ two stable device nodes ]` (each an ext4 with root and /nix/store;
  by-partuuid or a fixed node, not by-partlabel, since the labels move), `update.currentFrom = "/"`,
  `uki.enable = false`. Slot selection (decided): the kernel command line has a fixed
  `root=PARTLABEL=<name>` (Zephyr loads the kernel, the command line is built into the Image, CMDLINE_FORCE), so
  `activate` swaps the GPT partition names of the active and the new slot:
  `activate = ''swap_labels "$OLD_DEV" "$SLOT_DEV"'';`. `swap_labels` (and `relabel <dev> <label>`)
  are helpers of `bb-update` (sfdisk, util-linux-minimal, pulled into the closure only when
  `update.enable`): they `sfdisk --dump` the disk, edit the names and write the table back ONCE
  (`--no-reread --no-tell-kernel`), then read it again to verify. The names of /sys and
  /dev/disk/by-partlabel stay stale until the next boot, which is what is wanted. A power cut
  before the write leaves the old slot active (the written slot is not selectable by name); the
  write of the table itself is one table update. The new slot is written first (its first MiB is
  zeroed on any failure), so there are always two valid partitions. There is no automatic
  rollback yet (no boot counting: a new slot that does not boot needs the label swap undone
  from outside). The kernel Image lives in flash, so slot updates do not update the kernel.
- S31 requirement: no stable init entry point exists without help. The fixed command line
  (`root=PARTLABEL=root`, no `init=`) makes the kernel run `/sbin/init` of whichever slot it
  mounts, so every slot image needs `/sbin/init -> <toplevel>/init`. Use
  `config.busyboxInit.update.mkSlotImage { toplevel; extraMiB ? 64; volumeLabel ? "root"; sizeMiB ? null; minFreeMiB ? 32; }`
  (ext4 of the closure, `/sbin/init`, the empty etc, tmp and var, and `extraMiB` of free
  space) for the initial image and for the image given to `mkPackage`; the QEMU cases s31 and
  update boot without `init=`. Persistent state does not live in a slot (an update replaces the
  whole root): on the S31 it is a separate `data` partition, a part of the S31 machine entry.
- Luckfox: `slots` derived from ab-image: partitions `20-store-a`, `30-store-b`. Their labels
  are `nix-store_<version>` / `_empty`; the image backend writes the squashfs into the inactive
  one and `activate` runs `relabel $SLOT_DEV nix-store_$NEW_VERSION`; the old slot keeps its label and
  the oldest slot is the one reused, as sysupdate does. UKI installed to `/boot/EFI/Linux`, systemd-boot then
  selects the new entry (newest version sort key).

Implemented (step 4): options in nixos/busybox-init.nix, scripts nixos/busybox-init/update.sh
and update-lib.sh (the helpers `relabel` and `swap_labels`, sourced by the activate hook),
installed as `bb-update` (`check`, `install`, `slots`; exit codes in the script header; the
variables `BB_UPDATE_URL` and `BB_UPDATE_ACTIVATE` override the URL and the activate file;
exit code 8: no file in SHA256SUMS matches the image pattern; `update.sfdisk` ships only the
sfdisk binary of util-linux-minimal with its libraries). Differences from the sketch above: `update.auto` is
a respawn service `bb-update` that sleeps 60 s, then runs `bb-update install` every `interval`
seconds (not a `late` oneshot); `update.reboot` reboots after any successful install; the
image pattern `update.image` names the uncompressed file, the package file has `.zst` (or
`.xz`/`.gz`, handled by busybox) appended; `update.uki.pattern` names the UKI file (default
`<boot.uki.name>_@v.efi`); `update.decompressor` defaults to a copy of the zstd binary alone
(pkgs.zstd.bin also carries scripts that pull in bash). `slots` is empty by default: with fewer
than two existing slots `bb-update` refuses at run time (exit 3), nothing fails at evaluation;
the Luckfox derivation of the slots from ab-image is not done in the module (board side). The
running slot is found by the device number of the file system at `currentFrom` (no
dependence on /dev/root), compared with the device numbers of `slots`. The UKI step is
implemented but has no QEMU test. `mkPackage` is `config.busyboxInit.update.mkPackage`:
`{ image, version, ukis ? [ ], compression ? "zstd" }`, `image` a store path of a file, named
in the package by `update.image` (@v = version); `ukis` are store paths (named by `uki.pattern`)
or `{ file, name }`; the output has the layout of ab-image's sysupdate-package. Test: case
`update` of nixos/tests/busybox-init.nix (GPT disk, slot-a `root`, slot-b `root-spare`,
`root=PARTLABEL=root`, version 1 updates to version 2 from a package served by httpd out of a
read-only disk, label swap, second boot; also a package with a wrong hash: exit 4, labels
unchanged, slot wiped).

`system.build.sysupdate-package` stays the name (default.nix serves it). On the S31, which does
not import ab-image.nix, the S31 board module defines it itself (ext4 slot image from
`lib/make-ext4-fs.nix` with the toplevel closure, zstd, SHA256SUMS); a helper
`busyboxInit.update.mkPackage { image, version, ukis ? [ ], compression ? "zstd" }` is exported
by busybox-init.nix so that both boards produce identical layouts. The Luckfox uses ab-image's package as is (machines/luckfox-pico-mini/sd-image.nix sets `busyboxInit.update` with `uki.enable`).

## 6. Opt-out of systemd-sysupdate in ab-image.nix (bit-identical default)

`nixos/busybox-init.nix` cannot simply override `systemd.sysupdate` since the timer and
`systemd.sysupdate.transfers` would still be evaluated (harmlessly, but they reference
`config.systemd.package` and build a transfer definition tree under etc, which we exclude, so it
is actually harmless). The clean and explicit way is a switch:

machines/common/ab-image.nix:

    options.abImage.systemdSysupdate.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Install the systemd-sysupdate definitions and timer. Off for images that use
        busyboxInit's bb-update; the sysupdate-package is built either way (same layout).";
    };
    # in the first mkMerge element, wrap
    #   systemd.sysupdate = { ... };
    #   systemd.timers.systemd-sysupdate.wantedBy = ...;
    # as   (lib.mkIf cfg.systemdSysupdate.enable { systemd.sysupdate = ...; systemd.timers... })

`system.build.sysupdate-package` keeps being defined (Luckfox needs it). `cfg.autoUpdate`'s doc
mentions systemd; busybox-init reads `abImage.autoUpdate` for `update.auto`. With the default
`true` the NixOS evaluation is the same set of definitions as before (mkIf true is transparent),
so all other boards stay bit-identical; to be proved by comparing `nix-instantiate -A <m>
--eval -E` drvPaths of the existing machines before/after (the proof of unchanged drvPaths).
default.nix needs no change. busybox-init.nix sets `abImage.systemdSysupdate.enable = mkDefault
false` under `lib.mkIf config.busyboxInit.enable`, guarded by `options ? abImage` (cheap, option existence),
which keeps busybox-init.nix usable on boards without ab-image.nix (S31).
Partition-related `boot.initrd.systemd.repart` in ab-image.nix is already guarded by
`mkIf config.boot.initrd.systemd.enable` (false with busybox-init).

## 7. Testing without hardware

`nixos/tests/busybox-init.nix` (nix-build, repeatable, no sudo):

    nix-build nixos/tests/busybox-init.nix          # cases: s31, split-store, lowmem, lowmem-32, update, prune-unit
    nix-build nixos/tests/busybox-init.nix -A split-store

Design: an x86_64 NixOS configuration (eval `import (nixpkgs + "/nixos")`) with
`busyboxInit.enable = true`, the stub from section 1, scripted initrd with `virtio_blk`,
`virtio_pci`, `ext4`, `squashfs`; a `selftest` oneshot (stage late) and a few services:

- `hello`: respawn, writes a line each second to syslog (`log = "syslog"`),
- `crash`: respawn that exits once with a marker file to prove the restart,
- `order-a` and `order-b`: oneshots, b `after = [ "order-a" ]`, writing to a shared file,
- `selftest`: late oneshot: prints markers to the serial console, `TEST pid1=...`,
  `TEST init-exe=$(readlink /proc/1/exe)` (must be busybox), checks `sv status`, `logger -t t
  hi; logread | grep hi`, `ls /dev/disk/by-partlabel`, `cat /etc/passwd`, login not needed, the
  etc links, `mount` shows the expected store options; then `poweroff`.

Host side: the derivation (`runCommand` with `qemu_test`/`qemu`, `requiredSystemFeatures` not set;
uses `-accel kvm:tcg` so it also runs without /dev/kvm in the sandbox, tiny system boots in
seconds) builds
- an ext4 root image with `lib/make-ext4-fs.nix` containing the toplevel closure
  (`storeContents`), no root needed, plus (case `split-store`) a squashfs of the store as a second
  virtio disk that the scripted initrd mounts at /nix/store, which is the Luckfox shape; the
  single-ext4 case is the S31 shape (also run with the initrd-less variant on a custom kernel is
  **not** tested here because the stock nixos kernel has virtio as modules; the S31 hardware test
  covers "no initrd"),
- runs `qemu-system-x86_64 -nographic -no-reboot -serial file:$out/serial.log -kernel
  ... -initrd ... -append "console=ttyS0 root=... init=${toplevel}/init"`, with a timeout of 120 s,
- asserts with grep on `serial.log`: `TEST pid1` markers, `[init] order-b` after `[init] order-a`,
  `crash` restarted, syslog ring check passed, kernel line `reboot: Power down` (poweroff worked),
  qemu exit status 0, no `Kernel panic`, and then `fsck.ext4 -n` the root image (clean unmount
  proves `umount -a -r` ran).
- closure assertions in the same derivation: `nix-store -qR ${toplevel}` must not contain
  `perl`, `systemd-`, `bash-`, `util-linux` (the stronger check of section 1.6).

Additional eval-only checks, cheap and in the same file as `passthru.tests`:
`ash -n` on all generated scripts (`pkgs.runCommand` with `busybox ash -n`), and an eval of the
S31 and Luckfox shapes (musl `pkgsCross`, no build) to catch assertion failures.

A second, later test for the updater: run `bb-update` inside the same VM against a local `httpd`
(busybox) serving a fake `updates/` directory, with two loop-able slot images; check that the
inactive slot receives the image and that the hash check rejects a corrupted file.

## Open risks

1. Stub `systemd.package`: depends on `pkgs.systemd.passthru` attribute names staying stable;
   a future nixpkgs may read an attribute that is not passthru (e.g. `.version` or `outputs`).
   Mitigation: the check evaluates in CI for both boards; fallback is a real systemd with
   `systemdMinimal` kept out of the closure by `closure-of` filtering, which does not work for
   musl.
2. `system.build.etc` replacement drifts from upstream (new fields such as the `direct-symlink`
   mode and `.mode` conventions). Mitigation: reuse the same `makeEtcEntry` shell in a build-time
   `runCommandLocal`, and fail the build on unknown modes.
3. busybox pieces not verified on the pin: `runsv` following a symlinked `supervise`, `getty -L`
   syntax, `syslogd -C` plus `logread`, `umount -a -r` at shutdown, bind remount `ro`,
   `sha512crypt` on musl `login`. All covered by the QEMU test except the musl ones (S31
   hardware).
4. By-partlabel links without udev: a race at boot for USB storage. Bounded wait plus `mdev`
   hotplug. S31 mounts root in the kernel itself (`rootwait` in the cmdline).
5. Static uids: the nixpkgs warning applies. On the S31 persistent data lives on a separate
   `data` partition (a slot update replaces the whole root, so nothing on the root survives), and
   it survives updates: a changed uid of a service user silently changes the ownership of
   its files. Hence the explicit-id assertion.
6. S31 slot activation: label swap (section 5); no automatic rollback and no boot counting yet.
7. 11 MB RAM: busybox init + runsvdir + a runsv per service (about 100 KiB each) + syslogd ring
   16 KiB; the shell stage 2 is short lived. Not measured at design time (the S31 NFS root on hardware: MemTotal about 11192 kB, about 6.9 MB available). A QEMU experiment showed that stock NixOS with systemd does not boot at 11 MB even with zram or disk swap (OOM in early boot), which is why the S31 uses busybox-init. Recommended `busyboxInit.syslog.bufferKiB
   = 16` and `log = "none"` for noisy services.
8. Scripted initrd removal in 26.11 (Luckfox): phase 2.
9. Other NixOS modules relying on `system.activationScripts` or `systemd.tmpfiles` are silently
   inert; mitigated by the warnings, not eliminated.

## Decisions after review (2026-12-06, IRC #nixos-arm e8t)

- Namespace `busyboxInit.*` (top level), strict static uid/gid assertion, zstd on the target,
  opt-out name `abImage.systemdSysupdate.enable`.
- The systemd stub is optional: `busyboxInit.stubSystemd`, default `!config.boot.initrd.enable`.
  nixpkgs stage 1 takes udev from `config.systemd.package`, so a scripted initrd that uses udev
  needs the real package. Assertion: `stubSystemd` together with a udev-using scripted initrd is an
  eval error. The Luckfox session adds mdev in stage 1 on its side and then sets `stubSystemd = true`.
- The updater makes no bootloader assumptions: `activate` is a pure hook. Nothing in the module
  touches loader entries, default/fallback order or boot counting (Luckfox: write the UKI to
  ESP/EFI/Linux and leave systemd-boot alone).
- Luckfox registers `services.grow-root` (oneshot, stage early) after the core lands; ping on IRC.
- S31 slot selection: swap of the GPT partition names (`swap_labels` in `update.activate`), in
  one table write; the kernel command line (`root=PARTLABEL=...`) is built into the Image (CMDLINE_FORCE), Zephyr does not change it. No
  automatic rollback yet. The kernel Image lives in flash, so slot updates do not update it.
- Slot images come from `busyboxInit.update.mkSlotImage` (adds `/sbin/init`, free space); a
  repeated `bb-update install` before the reboot is a no-op (marker `/run/bb-update.installed`).
- No rollback means no `update.auto` by default (it stays false): a new slot that fails to boot
  and is repaired from outside would, with auto, install the same version again. `auto` needs
  boot counting or a record of rejected versions first.
