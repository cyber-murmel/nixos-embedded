# ESP32-S31-Function-CoreBoard-1: the root file system on a USB stick, two slots (A/B) and a
# data partition. See README.md. No systemd, no initrd: busybox is PID 1 (nixos/busybox-init.nix).
#
# The kernel command line is built into the Image (CONFIG_CMDLINE_FORCE=y, pkgs/default.nix
# attribute kernel-stick: root=PARTLABEL=root, no init=), so neither the kernel nor the command
# line is part of a slot. Each slot is an ext4 with the closure
# of the system and /sbin/init pointing to its init. An update writes the other slot and swaps the
# GPT names of the two (activate hook): the slot named `root` is the one that boots.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  id = config.system.image.id;
  version = config.system.image.version;
  bp = pkgs.buildPackages;
  upd = config.busyboxInit.update;

  # Stable nodes of the slots (GPT names are swapped by the update, so by-partlabel does not
  # do). Not by-partuuid: busybox blkid does not print the PARTUUID, so mdev.sh has no such links.
  # earlyCommands below makes these nodes from the partitions 1, 2 and 3 of the disk that holds
  # `/`, whatever the disk is (USB stick sda, SD card mmcblk0p*).
  slotA = "/dev/s31-slot-a";
  slotB = "/dev/s31-slot-b";
  dataDev = "/dev/s31-data";

  slotMiB = config.s31.slotSizeMiB;
  slotImage = upd.mkSlotImage {
    toplevel = config.system.build.toplevel;
    sizeMiB = slotMiB;
    minFreeMiB = 32;
  };

  dataSize = "32M";

  sdImage =
    bp.runCommand "${id}-image"
      {
        nativeBuildInputs = [
          bp.util-linux
          bp.e2fsprogs
          bp.zstd
        ];
      }
      ''
        slot=${toString slotMiB}
        data=$(numfmt --from=iec ${dataSize})
        data=$(( data / 1048576 ))
        mkdir -p $out/sd-image empty
        img=${id}_${version}.img
        truncate -s $(( 1 + 2 * slot + data + 1 ))M $img

        # root = slot A (active), root-spare = slot B (empty), data = persistent /var
        sfdisk --quiet $img <<EOT
        label: gpt
        label-id: 45533331-0000-4000-8000-000000000000
        start=1M, size=''${slot}M, type=L, name="root", uuid=45533331-0000-4000-8000-000000000001
        size=''${slot}M, type=L, name="root-spare", uuid=45533331-0000-4000-8000-000000000002
        size=''${data}M, type=L, name="data", uuid=45533331-0000-4000-8000-000000000003
        EOT
        sfdisk -d $img

        dd if=${slotImage} of=$img bs=1M seek=1 conv=notrunc status=none
        mke2fs -q -t ext4 -L data -U 45533331-0000-4000-8000-000000000103 \
          -E root_owner=0:0,hash_seed=45533331-0000-4000-8000-000000000203 \
          -d empty data.img ''${data}M
        dd if=data.img of=$img bs=1M seek=$(( 1 + 2 * slot )) conv=notrunc status=none

        zstd -q -T$NIX_BUILD_CORES -3 $img -o $out/sd-image/$img.zst
      '';
in
{
  imports = [ ../../nixos/busybox-init.nix ];

  # The same option as machines/common/ab-image.nix (nixos/custom.nix sets it for every machine).
  options.abImage.updateUrl = lib.mkOption {
    type = lib.types.str;
    default = "http://updates.lan/${id}/";
    defaultText = lib.literalExpression ''"http://updates.lan/''${config.system.image.id}/"'';
    description = "Base URL serving the files of system.build.sysupdate-package.";
  };
  options.s31.slotSizeMiB = lib.mkOption {
    type = lib.types.ints.positive;
    default = 256;
    description = ''
      Size of each of the two slot partitions and of the file system in them. Fixed, so that a later
      and bigger system still fits; the build fails with less than 32 MiB free.
    '';
  };
  # busybox-init.nix sets it when the option set exists; there is no systemd-sysupdate here
  options.abImage.systemdSysupdate.enable = lib.mkOption {
    type = lib.types.bool;
    default = false;
    internal = true;
    description = "Unused, only so that nixos/busybox-init.nix can switch it off.";
  };

  config = {
    nixpkgs.buildPlatform.system = builtins.currentSystem; # cross compile
    nixpkgs.hostPlatform = import ./platform.nix;

    system.image = {
      id = "nixos-esp32s31-coreboard1";
      version = lib.mkDefault "1"; # bump in nixos/custom.nix for every release
    };

    busyboxInit = {
      enable = true;
      stubSystemd = true;
      # rv32 has no settimeofday syscall (64 bit time only), which hwclock of busybox 1.37 needs
      package = pkgs.busybox.override {
        extraConfig = ''
          CONFIG_HWCLOCK n
        '';
      };
      update = {
        enable = true;
        auto = false;
        url = config.abImage.updateUrl;
        slots = [
          slotA
          slotB
        ];
        image = "${id}_@v.slot.ext4";
        # the new slot takes the name `root`, which the fixed command line boots from
        activate = ''swap_labels "$OLD_DEV" "$SLOT_DEV"'';
      };
    };

    # The nodes of the slots and /var (partition 3), from the disk of `/`.
    busyboxInit.earlyCommands = ''
      m=
      while read -r _ _ mm _ mp _; do [ "$mp" = / ] && m=$mm; done < /proc/self/mountinfo
      disk=
      [ -n "$m" ] && disk=$(readlink -f /sys/dev/block/$m/.. 2> /dev/null)
      dn=''${disk##*/}
      # / not on a partitioned block device (e.g. NFS): no slots, no data partition
      [ -n "$dn" ] && [ -d "/sys/class/block/$dn" ] || dn=
      [ -n "$dn" ] && for s in /sys/class/block/$dn/$dn*; do
        [ -e "$s/partition" ] || continue
        case $(cat "$s/partition") in
          1) ln -sfn /dev/''${s##*/} ${slotA} ;;
          2) ln -sfn /dev/''${s##*/} ${slotB} ;;
          3) ln -sfn /dev/''${s##*/} ${dataDev} ;;
        esac
      done
      mkdir -p /var
      [ -e ${dataDev} ] && mount -t ext4 -o noatime ${dataDev} /var || echo "busybox-init: cannot mount ${dataDev} on /var" > /dev/kmsg
    '';

    fileSystems = {
      "/" = {
        device = "/dev/disk/by-partlabel/root";
        fsType = "ext4";
        options = [ "noatime" ];
      };
      # logs and state survive an update; mounted by earlyCommands (it needs the node above)
      "/var" = {
        device = dataDev;
        fsType = "ext4";
        options = [
          "noauto"
          "noatime"
        ];
      };
    };

    # No keyboard-less login without a password: a root shell on the serial console for bring-up,
    # a normal login as soon as nixos/custom.nix gives root a password.
    busyboxInit.console.login =
      let
        r = config.users.users.root;
        hasPassword =
          r.hashedPassword != null
          || r.hashedPasswordFile != null
          || r.initialPassword != null
          || r.initialHashedPassword != null
          || r.password != null;
      in
      lib.mkDefault (if hasPassword then "login" else "shell");

    # USB Ethernet adapter on the OTG port (the drivers are built into the kernel)
    busyboxInit.dhcp.interfaces = [ "eth0" ];

    # Services built on systemd units do nothing here (no sshd, mDNS or resolved yet).
    services.avahi.enable = lib.mkForce false;
    services.openssh.enable = lib.mkForce false;
    services.resolved.enable = lib.mkForce false;
    networking.wireless.enable = lib.mkForce false;
    # sudo, su and the setuid wrappers pull in PAM (which needs systemd libs); busybox login does not
    security.sudo.enable = lib.mkForce false;
    security.wrappers = lib.mkForce { };
    programs.nano.enable = lib.mkForce false; # and with it `file`: 14 MB
    users.users.nixos.uid = 1000;

    system.build.sdImage = sdImage;
    system.build.sysupdate-package = upd.mkPackage {
      image = slotImage;
      inherit version;
    };
  };
}
