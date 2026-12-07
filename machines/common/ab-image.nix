# A/B appliance image with OTA updates through systemd-sysupdate, adapted from
# https://github.com/applicative-systems/nixos-appliance-ota-update
# (https://nixcademy.com/posts/immutable-ab-system-partitions-with-nixos-for-ota-updates-with-systemd-sysupdate/)
#
# Boot chain: firmware/U-Boot (UEFI) -> systemd-boot -> UKI (kernel + initrd + cmdline).
# Every UKI mounts the read-only Nix store of its own version, so an update is
# a new UKI plus a new store image, and the previous version stays bootable.
#
# abImage.slots = "partition" (GPT):
#   [00-bootloader]  placeholder for raw bootloaders (abImage.bootloaderArea)
#   10-esp           systemd-boot, UKIs, board files
#   20-store-a       nix-store_<version>   (squashfs)
#   30-store-b       _empty, filled by systemd-sysupdate
#   40-root          ext4, grown to the card size on first boot (systemd-repart)
#
# abImage.slots = "file" (MBR, for boot ROMs that can't read GPT):
#   1  FAT  ESP + board files (boot flag)
#   2  ext4 root, holds /slots/nix-store_<version>.raw, loop mounted by the initrd;
#      grown on first boot by growpart. No partition table is written on the device.
#
# Release flow: bump system.image.version, `nix-build` (or -A
# <machine>.config.system.build.sysupdate-package) and serve the update packages at
# abImage.updateUrl, e.g. with `nix-shell --run serve-updates`.
{ config, pkgs, lib, modulesPath, ... }:

let
  cfg = config.abImage;

  inherit (pkgs.stdenv.hostPlatform) efiArch;
  inherit (config.image) baseName;
  inherit (config.system.image) id version;
  inherit (config.system.boot.loader) ukiFile;
  inherit (config.boot.uki) name;

  buildPkgs = cfg.buildPackages;
  partitionSlots = cfg.slots == "partition";

  partlabel = name: "/dev/disk/by-partlabel/${config.image.repart.partitions.${name}.repartConfig.Label}";

  # File slots: the store image is built separately so that it can be put into the root file system.
  storeImage = buildPkgs.callPackage "${modulesPath}/../lib/make-squashfs.nix" {
    fileName = "${id}_${version}.nix-store";
    storeContents = [ config.system.build.toplevel ];
    comp = "zstd -Xcompression-level 19";
  };
  copyStore =
    if partitionSlots then
      "cp ${config.system.build.image}/${id}_${version}.nix-store.raw $out/"
    else
      "cp ${storeImage} $out/${id}_${version}.nix-store.raw";

  source = {
    Path = cfg.updateUrl;
    Type = "url-file";
  };

  # Update images are NOT signature checked yet. Before using this outside a
  # trusted network, sign SHA256SUMS with GPG and remove this.
  Transfer.Verify = "no";

  # Default image: repart's output (GPT) or the split partitions put into an MBR (file slots).
  sdImage =
    buildPkgs.runCommand "${baseName}-sd-image"
      {
        nativeBuildInputs = [
          buildPkgs.util-linux
          buildPkgs.zstd
        ];
      }
      (''
        img=${baseName}.img
      ''
    + (
      if partitionSlots then
        ''
          cp --sparse=always ${config.system.build.image}/${baseName}.raw "$img"
          chmod u+w "$img"
        ''
      else
        ''
          esp=${config.system.build.image}/${baseName}.esp.raw
          root=${config.system.build.image}/${baseName}.root.raw
          espSectors=$(( $(stat -c %s $esp) / 512 ))
          rootSectors=$(( $(stat -c %s $root) / 512 ))
          rootStart=$(( 2048 + espSectors ))
          truncate -s $(( (rootStart + rootSectors) * 512 )) "$img"
          sfdisk --no-reread --no-tell-kernel "$img" <<EOF
          label: dos
          start=2048, size=$espSectors, type=c, bootable
          start=$rootStart, size=$rootSectors, type=83
          EOF
          dd if=$esp of="$img" bs=512 seek=2048 conv=notrunc,sparse
          dd if=$root of="$img" bs=512 seek=$rootStart conv=notrunc,sparse
        ''
    )
    + ''
      sfdisk -d "$img"
      ${cfg.postProcess}
      mkdir -p $out/sd-image
      zstd -T$NIX_BUILD_CORES -3 "$img" -o $out/sd-image/$img.zst
    '');
in
{
  imports = [
    (modulesPath + "/image/repart.nix")
  ];

  options.abImage = {
    updateUrl = lib.mkOption {
      type = lib.types.str;
      default = "http://updates.lan/${id}/";
      defaultText = lib.literalExpression ''"http://updates.lan/''${config.system.image.id}/"'';
      description = "Base URL serving the files of system.build.sysupdate-package.";
    };

    systemdSysupdate.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Install the systemd-sysupdate definitions and timer. The sysupdate-package is
        built either way.
      '';
    };

    autoUpdate = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether the systemd-sysupdate timer installs new versions by itself. Otherwise
        update with `updatectl update && reboot`. To also reboot into a new version
        automatically, set `systemd.sysupdate.reboot.enable`.
      '';
    };

    slots = lib.mkOption {
      type = lib.types.enum [
        "partition"
        "file"
      ];
      default = "partition";
      description = ''
        Where the Nix store versions live: GPT partitions, or files on the root
        file system of an MBR disk (for boot ROMs that only read MBR).
      '';
    };

    storeSlotSize = lib.mkOption {
      type = lib.types.str;
      default = "2G";
      description = "Size of each store partition (slots = partition).";
    };

    espSize = lib.mkOption {
      type = lib.types.str;
      default = "256M";
      description = "Size of the ESP. It holds two UKIs and the board files.";
    };

    rootSize = lib.mkOption {
      type = lib.types.str;
      default = "512M";
      description = "Initial size of the root partition (slots = partition); it grows on first boot.";
    };

    bootloaderArea = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 0;
      description = ''
        MiB at the start of the disk reserved for raw bootloaders (slots = partition).
        A placeholder partition covers the area behind the GPT so that nothing is put there.
      '';
    };

    postProcess = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Commands run on the uncompressed `$img` before compression, e.g. writing bootloaders.";
    };

    buildPackages = lib.mkOption {
      type = lib.types.raw;
      default = pkgs.buildPackages;
      defaultText = lib.literalExpression "pkgs.buildPackages";
      description = "Package set with fast native tools for hashing and compressing the images.";
    };
  };

  config = lib.mkMerge [
    {
      system.image = {
        id = lib.mkOptionDefault "nixos-${config.networking.hostName}";
        version = lib.mkDefault "1"; # bump in nixos/custom.nix for every release
      };

      # The README's build command builds this attribute.
      system.build.sdImage = lib.mkDefault sdImage;

      image.repart = {
        name = id;
        split = true; # the store also becomes a separate update file

        partitions = {
          "10-esp" = {
            contents = {
              "/EFI/BOOT/BOOT${lib.toUpper efiArch}.EFI".source =
                "${pkgs.systemd}/lib/systemd/boot/efi/systemd-boot${efiArch}.efi";
              "/EFI/Linux/${ukiFile}".source = "${config.system.build.uki}/${ukiFile}";
              "/loader/loader.conf".source = pkgs.writeText "loader.conf" ''
                timeout 3
              '';
            };
            repartConfig = {
              Type = "esp";
              Label = "ESP";
              Format = "vfat";
              SizeMinBytes = cfg.espSize;
              SizeMaxBytes = cfg.espSize;
              SplitName = if partitionSlots then "-" else "esp";
            };
          };
        };
      };

      fileSystems."/boot" = {
        device = if partitionSlots then partlabel "10-esp" else "/dev/disk/by-label/ESP";
        fsType = "vfat";
        options = [ "umask=0077" ];
      };
    }

    (lib.mkIf cfg.systemdSysupdate.enable {
      systemd.sysupdate = {
        enable = true;

        transfers = {
          "10-nix-store" = {
            Source = source // {
              MatchPattern = [ "${id}_@v.nix-store.raw.zst" ];
            };
            Target =
              if partitionSlots then
                {
                  # Only partitions labelled nix-store_<version> or _empty qualify, so
                  # other partitions of the same GPT type are left alone.
                  InstancesMax = 2;
                  Path = "auto";
                  MatchPattern = "nix-store_@v";
                  Type = "partition";
                  MatchPartitionType = "linux-generic";
                  ReadOnly = "yes";
                }
              else
                {
                  InstancesMax = 2;
                  Path = "/slots";
                  MatchPattern = "nix-store_@v.raw";
                  Mode = "0444";
                  Type = "regular-file";
                };
            inherit Transfer;
          };

          "20-boot-image" = {
            Source = source // {
              MatchPattern = [ "${name}_@v.efi" ];
            };
            Target = {
              InstancesMax = 2;
              MatchPattern = [ "${name}_@v.efi" ];
              Mode = "0444";
              Type = "regular-file";
            }
            // (
              if partitionSlots then
                {
                  Path = "/EFI/Linux";
                  PathRelativeTo = "boot";
                }
              else
                {
                  # systemd accepts an MBR partition as $BOOT only with type 0xef,
                  # but the Pi firmware needs FAT (0x0c), so name the ESP mount directly.
                  Path = "/boot/EFI/Linux";
                }
            );
            inherit Transfer;
          };
        };
      };

      systemd.timers.systemd-sysupdate.wantedBy = lib.mkIf (!cfg.autoUpdate) (lib.mkForce [ ]);
    })

    {
      # The store is zstd compressed: a partition slot image is mostly zero padding.
      # sysupdate decompresses url-file sources before writing them.
      system.build.sysupdate-package =
        buildPkgs.runCommand "sysupdate-package-${version}" { nativeBuildInputs = [ buildPkgs.zstd ]; }
          ''
            mkdir $out
            cp ${config.system.build.uki}/${ukiFile} $out/
            ${copyStore}
            cd $out
            zstd -q -T$NIX_BUILD_CORES -3 --rm ${id}_${version}.nix-store.raw
            sha256sum * > SHA256SUMS
          '';
    }

    (lib.mkIf partitionSlots {
      fileSystems = {
        "/" = {
          device = partlabel "40-root";
          fsType = "ext4";
          autoResize = true;
        };
        "/nix/store" = {
          device = partlabel "20-store-a";
          fsType = "squashfs";
        };
      };

      # Grow the root partition to the size of the card on first boot.
      # (a board with a scripted initrd must grow the root partition itself, see
      # machines/luckfox-pico-mini)
      boot.initrd.systemd.repart = lib.mkIf config.boot.initrd.systemd.enable {
        enable = true;
        discard = false;
      };
      systemd.repart.partitions."40-root".Type = "root";

      # Partition definitions are processed in alphabetical order.
      image.repart.partitions = {
        "00-bootloader" = lib.mkIf (cfg.bootloaderArea > 0) {
          repartConfig = {
            Type = "linux-generic";
            Label = "bootloader";
            # repart starts the first partition at 1 MiB
            SizeMinBytes = "${toString (cfg.bootloaderArea - 1)}M";
            SizeMaxBytes = "${toString (cfg.bootloaderArea - 1)}M";
            SplitName = "-";
          };
        };

        "20-store-a" = {
          storePaths = [ config.system.build.toplevel ];
          nixStorePrefix = "/";
          repartConfig = {
            Type = "linux-generic";
            Label = "nix-store_${version}";
            Minimize = "off";
            SizeMinBytes = cfg.storeSlotSize;
            SizeMaxBytes = cfg.storeSlotSize;
            Format = "squashfs";
            ReadOnly = "yes";
            SplitName = "nix-store";
          };
        };

        "30-store-b".repartConfig = {
          Type = "linux-generic";
          Label = "_empty";
          Minimize = "off";
          SizeMinBytes = cfg.storeSlotSize;
          SizeMaxBytes = cfg.storeSlotSize;
          SplitName = "-";
        };

        "40-root".repartConfig = {
          Type = "root";
          Format = "ext4";
          Label = "root";
          Minimize = "off";
          SizeMinBytes = cfg.rootSize;
          SizeMaxBytes = cfg.rootSize;
          SplitName = "-";
        };
      };
    })

    (lib.mkIf (!partitionSlots) {
      assertions = [
        {
          assertion = cfg.bootloaderArea == 0;
          message = "abImage.bootloaderArea is only supported with abImage.slots = \"partition\"";
        }
      ];

      fileSystems = {
        "/" = {
          device = "/dev/disk/by-label/root";
          fsType = "ext4";
          autoResize = true;
        };
        # The initrd fstab keeps the device path as is, so it names the file below /sysroot.
        "/nix/store" = {
          device = "/sysroot/slots/nix-store_${version}.raw";
          fsType = "squashfs";
          options = [
            "loop"
            "ro"
          ];
          depends = [ "/" ];
          neededForBoot = true;
        };
      };

      # repart only handles GPT disks
      boot.growPartition = true;

      image.repart.partitions."40-root" = {
        contents."/slots/nix-store_${version}.raw".source = storeImage;
        repartConfig = {
          Type = "root";
          Format = "ext4";
          Label = "root";
          # just big enough for the first slot; growpart extends it on first boot
          Minimize = "guess";
          SplitName = "root";
        };
      };
    })
  ];
}
