# Native aarch64 userspace for boards that use a stock nixpkgs kernel.
#
# Cross compiled systems get no cache.nixos.org hits, so their kernel (several
# thousand modules for the generic config) is built locally. Built natively as
# aarch64-linux, kernel and userspace come from the binary cache, and only small
# derivations run under binfmt emulation (boot.binfmt.emulatedSystems on the
# build machine). Same approach as machines/bpi-r4-pro.
#
# Board firmware (U-Boot, TF-A) should still come from `crossPkgs`, which this
# module passes as a module argument.
{ config, pkgs, lib, ... }:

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
{
  # overrides the cross setting of machines/generic-aarch64
  nixpkgs.buildPlatform = lib.mkForce config.nixpkgs.hostPlatform;

  _module.args.crossPkgs = crossPkgs;

  # Hashing and compression of the finished image with native tools.
  abImage.buildPackages = crossPkgs.buildPackages;

  # systemd-repart runs in a user namespace, which qemu-user can't create
  # (unshare needs a single-threaded process). Run the image tools natively:
  # with stdenvNoCC from the cross set, the architecture is still arm64.
  system.build.image = lib.mkForce (
    config.image.repart.image.override {
      inherit (crossPkgs)
        stdenvNoCC
        runCommand
        python3
        black
        ruff
        mypy
        fakeroot
        util-linux
        dosfstools
        mtools
        e2fsprogs
        squashfsTools
        zstd
        ;
      systemd = crossPkgs.buildPackages.systemd;
    }
  );
}
