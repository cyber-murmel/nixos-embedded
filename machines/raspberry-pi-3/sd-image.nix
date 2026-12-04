# Raspberry Pi 3 / Zero 2 W (64 bit): A/B image with store files on an MBR disk,
# see machines/common/ab-image.nix and machines/common/raspberry-pi.nix.
{ pkgs, ... }:

{
  imports = [
    ../generic-aarch64/sd-image.nix
    ../common/raspberry-pi.nix
    ../common/native-aarch64.nix # stock kernel and U-Boot from cache.nixos.org
  ];

  system.image.id = "nixos-raspberry-pi-3";

  raspberryPi = {
    uboot = pkgs.ubootRaspberryPi3_64bit;
    configTxt = ''
      # Boot in 64-bit mode.
      arm_64bit=1

      # Otherwise the serial output will be garbled.
      core_freq=250
    '';
    firmwareDtbs = [
      "bcm2710-rpi-3-b.dtb"
      "bcm2710-rpi-3-b-plus.dtb"
      "bcm2710-rpi-cm3.dtb"
      "bcm2710-rpi-zero-2-w.dtb"
    ];
    dtbs = map (d: "broadcom/${d}.dtb") [
      "bcm2837-rpi-3-a-plus"
      "bcm2837-rpi-3-b"
      "bcm2837-rpi-3-b-plus"
      "bcm2837-rpi-cm3-io3"
      "bcm2837-rpi-zero-2-w"
    ];
  };
}
