{ pkgs, lib, ... }:

let
  nixos-hardware = builtins.fetchTarball {
    url = "https://github.com/NixOS/nixos-hardware/archive/274a526859231d19c0de183ffb3b97857461b6c8.tar.gz";
    sha256 = "02pv42p3ic6gr0i893k85hhbvzgpvm2lvz3fvsyz4ymiycsagnsa";
  };
in

{
  imports = [
    "${nixos-hardware}/nxp/imx93-evk"
  ];

  # the vendor kernel lacks EROFS (/etc overlay metadata image) and the other options of the A/B image
  boot.kernelPackages = lib.mkForce (
    pkgs.linuxPackagesFor (
      (pkgs.callPackage "${nixos-hardware}/nxp/imx93-evk/bsp/imx93-linux.nix" { }).override (old: {
        structuredExtraConfig = (old.structuredExtraConfig or { }) // lib.mapAttrs (_: lib.mkForce) (import ../common/kernel-config.nix { inherit lib; });
      })
    )
  );
  boot.initrd.includeDefaultModules = lib.mkForce false;

  boot.kernelParams = [ "console=ttyLP0,115200n8" ];

  # embedded in the UKI; the filtered DTB package keeps the vendor directory
  hardware.deviceTree.name = lib.mkForce "freescale/imx93-11x11-evk.dtb";
}
