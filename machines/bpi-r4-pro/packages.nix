# Board-specific packages for the Banana Pi BPI-R4 Pro 8X.
#
# The NixOS system itself is a native aarch64-linux build (cache.nixos.org hits,
# binfmt emulation for the few local steps). Kernel, U-Boot and ATF are compiled
# with a cross toolchain from the build machine, which is much faster than
# compiling them under qemu.
{ pkgs }:

let
  crossPkgs =
    if builtins.currentSystem == "aarch64-linux" then
      pkgs
    else
      import pkgs.path {
        localSystem = builtins.currentSystem;
        crossSystem = "aarch64-linux";
      };
in
rec {
  inherit crossPkgs;

  # Only the firmware files this board needs (keeps the image and the kernel's
  # EXTRA_FIRMWARE_DIR reference small). Firmware is architecture independent,
  # so the build machine's (cached) linux-firmware is used.
  firmware = crossPkgs.buildPackages.callPackage ./pkgs/firmware.nix { };

  kernel = crossPkgs.callPackage ./pkgs/linux.nix { inherit firmware; };
  kernelPackages = crossPkgs.linuxPackagesFor kernel;

  uboot = crossPkgs.callPackage ./pkgs/u-boot.nix { };
  atf = crossPkgs.callPackage ./pkgs/atf.nix { inherit uboot; };
}
