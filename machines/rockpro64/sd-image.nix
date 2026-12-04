# Pine64 RockPro64 (RK3399), booting from eMMC: A/B image, see machines/common/ab-image.nix.
# U-Boot (raw, behind the GPT) starts systemd-boot from the ESP through UEFI.
{ lib, crossPkgs, ... }:

let
  # TF-A for RK3399 is unfreeRedistributable, which
  # the plain crossPkgs refuses to evaluate; allow just that package
  fwPkgs = import crossPkgs.path {
    localSystem = crossPkgs.stdenv.buildPlatform;
    crossSystem = crossPkgs.stdenv.hostPlatform;
    config.allowUnfreePredicate = pkg: lib.getName pkg == "arm-trusted-firmware-rk3399";
  };

  # built from source with the combined binman output (nixpkgs ubootRockPro64 installs only idbloader.img and u-boot.itb); same recipe as ubootRockPro64
  uboot = fwPkgs.buildUBoot {
    defconfig = "rockpro64-rk3399_defconfig";
    extraMeta.platforms = [ "aarch64-linux" ];
    env.BL31 = "${fwPkgs.armTrustedFirmwareRK3399}/bl31.elf";
    filesToInstall = [ "u-boot-rockchip.bin" ];
  };
in

{
  imports = [
    ../generic-aarch64/sd-image.nix
    ../common/native-aarch64.nix # stock kernel from cache.nixos.org
  ];

  system.image.id = "nixos-rockpro64";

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
