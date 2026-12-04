# Libre Computer ROC-RK3328-CC: A/B image, see machines/common/ab-image.nix.
# U-Boot (raw, behind the GPT) starts systemd-boot from the ESP through UEFI.
{ crossPkgs, ... }:

let
  # nixpkgs has no prebuilt U-Boot for this board; same recipe as ubootRock64 / ubootRockPiE
  uboot = crossPkgs.buildUBoot {
    defconfig = "roc-cc-rk3328_defconfig";
    extraMeta.platforms = [ "aarch64-linux" ];
    env.BL31 = "${crossPkgs.armTrustedFirmwareRK3328}/bl31.elf";
    filesToInstall = [ "u-boot-rockchip.bin" ];
  };
in

{
  imports = [
    ../generic-aarch64/sd-image.nix
    ../common/native-aarch64.nix # stock kernel from cache.nixos.org
  ];

  system.image.id = "nixos-roc-rk3328-cc";

  abImage = {
    # u-boot-rockchip.bin is ~9 MiB (u-boot.itb lands at 8 MiB), so keep the partitions behind it
    bootloaderArea = 16;

    # idbloader + u-boot.itb at sector 64 (32 KiB), the standard Rockchip offset,
    # right behind the GPT entries (LBA 2-33)
    postProcess = ''
      dd if=${uboot}/u-boot-rockchip.bin of="$img" seek=64 bs=512 conv=notrunc
    '';
  };

  system.build.uboot = uboot;
}
