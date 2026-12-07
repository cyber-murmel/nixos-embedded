# ESP32-S31-Function-CoreBoard-1: Linux on hart 1 (rv32ima, no FPU, ilp32, musl), about 11 MB RAM.
# Zephyr (hart 0) loads Image from flash and starts it through OpenSBI. The command line is built into the Image
# (CONFIG_CMDLINE_FORCE, pkgs attribute kernel-stick).
# There is no initrd and no boot loader: the kernel mounts the root partition of the USB stick
# (root=PARTLABEL=root) and runs /sbin/init of the slot, see sd-image.nix.
{ pkgs, lib, ... }:

let
  s31 = import ./pkgs { nixpkgs = pkgs.path; };

  # NixOS wants a kernel package in the toplevel. The Image that runs is the one in the flash
  # (pkgs/default.nix, attribute kernel): this only carries version and attributes, and an empty
  # Image so that the slot does not hold a second copy.
  kernel = lib.makeOverridable (
    # nixos/modules/system/boot/kernel.nix overrides the kernel with patches and features
    _args:
    pkgs.runCommand "linux-esp32s31-${s31.kernelVersion}"
      {
        passthru = {
          version = s31.kernelVersion;
          modDirVersion = s31.kernelVersion;
          baseVersion = s31.kernelVersion;
          config = { };
          isModular = false;
          features = { };
        };
      }
      ''
        mkdir -p $out/lib/modules/${s31.kernelVersion}
        : > $out/Image
      ''
  ) { };
in
{
  boot.kernelPackages = pkgs.linuxPackagesFor kernel;
  # informational: nothing passes these to the kernel, busyboxInit takes the console from here
  boot.kernelParams = [ "console=ttyS0,115200n8" ];
  boot.kernelModules = lib.mkForce [ ];
  boot.initrd.enable = false;
  boot.loader.grub.enable = false;
  boot.loader.systemd-boot.enable = false;
  boot.loader.generic-extlinux-compatible.enable = false;
  # the perlless profile's /etc overlay needs the systemd initrd, busyboxInit links /etc
  system.etc.overlay.enable = false;
}
