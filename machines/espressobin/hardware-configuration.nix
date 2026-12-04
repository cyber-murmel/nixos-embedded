{ pkgs, lib, ... }:

{
  boot = {
    # Armada 3720 drivers are built in (see linux.nix)
    kernelPackages = import ./linux.nix { inherit pkgs lib; };
    initrd.includeDefaultModules = false;

    # Armada 3720 UART (mvebu-uart driver)
    kernelParams = [ "console=ttyMV0,115200n8" ];
  };

  # No single DTB is pinned: the board exists as v5/v7, with and without eMMC. The
  # ESPRESSObin UKI carries all of them (espressobin/sd-image.nix); the Ultra, which
  # imports this file, sets hardware.deviceTree.name instead.
}
