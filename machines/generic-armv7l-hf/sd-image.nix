# Generic armv7l A/B image (machines/common/ab-image.nix), cross compiled on the build machine.
# Used as a base by the armv7 boards; on its own it boots on any UEFI firmware.
{ pkgs, lib, ... }:

{
  nixpkgs.buildPlatform.system = builtins.currentSystem; # cross compile
  nixpkgs.hostPlatform = lib.mkDefault lib.systems.examples.armv7l-hf-multiplatform;

  imports = [
    ../common/ab-image.nix
  ];

  system.image.id = lib.mkDefault "nixos-generic-armv7l-hf";

  boot.kernelPackages = lib.mkDefault pkgs.linuxPackages_latest;
}
