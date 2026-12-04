{ pkgs, lib, ... }:

{
  boot.kernelPackages = import ./linux.nix { inherit pkgs lib; };
  boot.kernelParams = [ "console=ttymxc0,115200n8" ];
}
