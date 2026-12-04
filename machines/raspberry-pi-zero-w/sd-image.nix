# Raspberry Pi Zero W (armv6l): A/B image with store files on an MBR disk,
# see machines/common/ab-image.nix and machines/common/raspberry-pi.nix.
{ pkgs, lib, ... }:

{
  nixpkgs.buildPlatform.system = builtins.currentSystem; # cross compile
  nixpkgs.hostPlatform = lib.systems.examples.raspberryPi;

  imports = [
    ../common/ab-image.nix
    ../common/raspberry-pi.nix
  ];

  system.image.id = "nixos-raspberry-pi-zero-w";
  abImage.storeSlotSize = "1G";

  raspberryPi = {
    uboot = pkgs.ubootRaspberryPiZero;
    configTxt = ''
      # overclock some (https://www.tomshardware.com/how-to/overclock-any-raspberry-pi#overclocking-values-for-all-models-of-pi-xa0)
      arm_freq=1100
      core_freq=450
      over_voltage=6
      gpu_freq=500
    '';
    firmwareDtbs = [ "bcm2708-rpi-zero-w.dtb" ];
    # arm32 kernels install their DTBs flat
    dtbs = [ "bcm2835-rpi-zero-w.dtb" ];
  };
}
