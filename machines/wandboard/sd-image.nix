# Wandboard (i.MX6): A/B image, see machines/common/ab-image.nix.
#
# The i.MX6 boot ROM reads the SPL at 1 KiB, which is where the GPT partition entries
# normally are (LBA 2-33). The entries are moved to LBA 2016-2047, right in front of the
# ESP at 1 MiB. libfdisk (systemd-repart, systemd-sysupdate) keeps that location when it
# rewrites the table; it only falls back to LBA 2 when rebuilding a corrupt primary header.
#
#   1 KiB    SPL
#   69 KiB   u-boot.img
#   768 KiB  U-Boot environment (8 KiB)
#   1008 KiB GPT partition entries
#   1 MiB    ESP, ...
{ config, pkgs, ... }:

let
  uboot = pkgs.ubootWandboard;
in
{
  imports = [
    ../generic-armv7l-hf/sd-image.nix
  ];

  system.image.id = "nixos-wandboard";
  abImage = {
    storeSlotSize = "1G";
    postProcess = ''
      ${config.abImage.buildPackages.gptfdisk}/bin/sgdisk --move-main-table=2016 "$img"
      if [ $(stat -c %s ${uboot}/u-boot.img) -gt $(( (768 - 69) * 1024 )) ]; then
        echo "u-boot.img overlaps the U-Boot environment" >&2
        exit 1
      fi
      dd if=${uboot}/SPL of="$img" seek=1 bs=1k conv=notrunc
      dd if=${uboot}/u-boot.img of="$img" seek=69 bs=1k conv=notrunc
      sfdisk -d "$img"
    '';
  };

  system.build.uboot = uboot;
}
