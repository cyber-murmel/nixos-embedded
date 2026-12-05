{ pkgs, lib, ... }:

let
  nixos-hardware = builtins.fetchTarball {
    url = "https://github.com/NixOS/nixos-hardware/archive/274a526859231d19c0de183ffb3b97857461b6c8.tar.gz";
    sha256 = "02pv42p3ic6gr0i893k85hhbvzgpvm2lvz3fvsyz4ymiycsagnsa";
  };
in

{
  boot.kernelPackages = pkgs.linuxPackagesFor (
    pkgs.callPackage ./linux.nix { inherit nixos-hardware; }
  );

  # the generic initrd module list doesn't match the vendor kernel, the drivers needed to boot are built in
  boot.initrd.includeDefaultModules = lib.mkForce false;

  boot.kernelParams = [
    "earlycon=imx7ulp-lpuart,0x44380000,115200"
    "console=ttyLP0,115200n8"
  ];

  # QSBASE93 with both Ethernet ports, GPU and microSD (linux-qs93-qsbase93.patch), embedded in the UKI
  hardware.deviceTree = {
    enable = true;
    name = "freescale/imx93-qs93-5210-qsbase93.dtb";
    filter = "imx93-qs93-5210-qsbase93.dtb";
  };
}
