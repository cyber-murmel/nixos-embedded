# NXP i.MX93 EVK: A/B image, see machines/common/ab-image.nix.
# The vendor U-Boot (nixos-hardware, distro_bootcmd + EFI_LOADER) starts systemd-boot from the ESP.
{ pkgs, ... }:

{
  imports = [
    ../generic-aarch64/sd-image.nix
  ];

  system.image.id = "nixos-imx93-evk";

  abImage = {
    # flash.bin (ELE firmware, DDR training, ATF, U-Boot) lives at 32 KiB, behind the GPT entries
    bootloaderArea = 8;
    postProcess = ''
      dd if=${pkgs.imx93-boot}/image/flash.bin of="$img" bs=1k seek=32 conv=notrunc
    '';
  };
}
