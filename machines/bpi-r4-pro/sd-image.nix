# A/B appliance image for microSD (machines/common/ab-image.nix), with the
# firmware area the MT7988 boot ROM and BL2 expect.
#
# Disk layout (the first four entries are identical to frank-w's bpi-r4pro_sdmmc.img):
#
#   LBA 34      bl2         BL2, loaded by the boot ROM
#   LBA 8192    u-boot-env
#   LBA 9216    factory
#   LBA 13312   fip         BL31 + U-Boot, BL2 finds it by GPT name
#   then        ESP         systemd-boot, UKIs
#               nix-store_<version>   slot A (squashfs)
#               _empty                slot B, filled by systemd-sysupdate
#               root        ext4, grows to fill the card on first boot
{ config, pkgs, lib, bpi, ... }:

let
  inherit (config.image) baseName;

  # Fast native tools for post-processing, the input image is just data.
  buildPkgs = bpi.crossPkgs.buildPackages;

  # Firmware area, in 512 byte sectors (see the layout above).
  bl2Start = 34;
  bl2Size = 8158;
  envStart = 8192;
  envSize = 1024;
  factoryStart = 9216;
  factorySize = 4096;
  fipStart = 13312;
  fipSize = 4096;
  # The OS partitions have to start behind the fip partition.
  firmwareEnd = fipStart + fipSize;

  # GPT type of the firmware partitions: "Linux filesystem", as in frank-w's image.
  linuxGuid = "0FC63DAF-8483-4772-8E79-3D69D8477DE4";

  sdImage =
    buildPkgs.runCommand "${baseName}-sd-image"
      {
        nativeBuildInputs = [
          buildPkgs.util-linux
          buildPkgs.zstd
        ];
      }
      ''
        img=${baseName}.img
        cp --sparse=always ${config.system.build.image}/${baseName}.raw "$img"
        chmod u+w "$img"

        sfdisk -d "$img" > table.old
        cat table.old

        # The firmware area has to be free: repart's first partition is only a
        # placeholder for it, all others must start behind the fip partition.
        grep -q 'name="_reserved"' table.old
        grep -E '^[^ ]+ : start=' table.old | grep -v 'name="_reserved"' | while read -r line; do
          start=$(echo "$line" | sed -E 's/.*start= *([0-9]+),.*/\1/')
          if [ "$start" -lt ${toString firmwareEnd} ]; then
            echo "partition overlaps the firmware area: $line" >&2
            exit 1
          fi
        done

        # Keep the OS partitions as they are, replace the placeholder and allow
        # partitions directly behind the GPT (repart's first usable LBA is higher).
        {
          grep -E '^(label|label-id|unit|sector-size):' table.old
          echo 'first-lba: ${toString bl2Start}'
          grep -E '^[^ ]+ : start=' table.old | grep -v 'name="_reserved"' | sed -E 's/^[^ ]+ : //'
          echo 'start=${toString bl2Start}, size=${toString bl2Size}, type=${linuxGuid}, name="bl2", attrs="LegacyBIOSBootable"'
          echo 'start=${toString envStart}, size=${toString envSize}, type=${linuxGuid}, name="u-boot-env", attrs="GUID:63"'
          echo 'start=${toString factoryStart}, size=${toString factorySize}, type=${linuxGuid}, name="factory", attrs="GUID:63"'
          echo 'start=${toString fipStart}, size=${toString fipSize}, type=${linuxGuid}, name="fip", attrs="GUID:63"'
        } > table.new
        cat table.new
        sfdisk --no-reread --no-tell-kernel "$img" < table.new
        sfdisk -d "$img"

        dd if=${bpi.atf}/bl2.img of="$img" bs=512 seek=${toString bl2Start} conv=notrunc
        dd if=${bpi.atf}/fip.bin of="$img" bs=512 seek=${toString fipStart} conv=notrunc

        mkdir -p $out/sd-image
        zstd -T$NIX_BUILD_CORES -3 "$img" -o $out/sd-image/$img.zst
      '';
in
{
  imports = [
    ../common/ab-image.nix
    ../common/native-aarch64.nix # native userspace, image tools run natively
  ];

  # Board packages (packages.nix), shared with hardware-configuration.nix.
  _module.args.bpi = import ./packages.nix { inherit pkgs; };

  system.image.id = "nixos-bpi-r4-pro";

  abImage = {
    updateUrl = lib.mkDefault "http://updates.lan/bpi-r4-pro/";
    autoUpdate = true;
  };

  # The firmware area replaces the placeholder partition.
  system.build.sdImage = sdImage;

  image.repart.partitions = {
    "00-reserved".repartConfig = {
      Type = "linux-generic";
      Label = "_reserved";
      SizeMinBytes = "9M";
      SizeMaxBytes = "9M";
      SplitName = "-";
    };

    # Only used if systemd-stub does not install the DTB embedded in the UKI.
    "10-esp".contents."/dtb/${config.hardware.deviceTree.name}".source =
      "${config.hardware.deviceTree.package}/${config.hardware.deviceTree.name}";
  };
}
