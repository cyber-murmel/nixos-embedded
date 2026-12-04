# Generic aarch64 A/B image (machines/common/ab-image.nix), cross compiled on the build machine.
# Used as a base by the aarch64 boards; on its own it boots on any UEFI firmware
# (e.g. U-Boot in SPI flash, EDK2, qemu with AAVMF).
{ lib, ... }:

{
  nixpkgs.buildPlatform.system = builtins.currentSystem; # cross compile; remove to build under emulation
  nixpkgs.hostPlatform = lib.mkDefault "aarch64-linux";

  imports = [
    ../common/ab-image.nix
  ];

  system.image.id = lib.mkDefault "nixos-generic-aarch64";
}
