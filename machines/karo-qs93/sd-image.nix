# Ka-Ro electronics QS93-5210 (NXP i.MX93) on QSBASE93: A/B image for microSD, see
# machines/common/ab-image.nix.
#
# The eMMC with the factory firmware stays as it is. The factory U-Boot reads u-boot.bin
# (u-boot.nix, UEFI enabled) raw from sector 0x800 (1 MiB) of the card and enters it with
# `go` (see README): it cannot read the FAT ESP. That U-Boot starts systemd-boot from the
# ESP, which is partition 2, behind the bootloader area.
{ pkgs, ... }:

let
  uboot = import ./u-boot.nix { inherit pkgs; };
  # the area from 1 MiB to here holds u-boot.bin
  areaEnd = 3; # MiB
in

{
  imports = [
    ../generic-aarch64/sd-image.nix
  ];

  system.image.id = "nixos-karo-qs93";

  abImage = {
    bootloaderArea = areaEnd;
    postProcess = ''
      size=$(stat -c %s ${uboot}/u-boot.bin)
      if [ "$size" -gt $(((${toString areaEnd} - 1) * 1024 * 1024)) ]; then
        echo "u-boot.bin ($size bytes) does not fit into the bootloader area" >&2
        exit 1
      fi
      dd if=${uboot}/u-boot.bin of="$img" bs=1M seek=1 conv=notrunc
    '';
  };

  system.build.firmware = uboot;
}
