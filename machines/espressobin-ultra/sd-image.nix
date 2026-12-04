# Globalscale ESPRESSObin Ultra (Marvell Armada 3720): A/B image, see machines/common/ab-image.nix.
#
# The Armada 3720 Boot ROM can't boot from microSD: the U-Boot + TF-A image is put on the
# ESP and written to SPI NOR once with `bubt` (see README). That (mainline) U-Boot then
# starts systemd-boot from the ESP through UEFI.
{ pkgs, ... }:

let
  fw = import ../espressobin/firmware.nix { inherit pkgs; };

  image = fw.mkFlashImage {
    name = "ultra";
    defconfig = "mvebu_espressobin_ultra-88f3720_defconfig";
    ddrTopology = 5; # DDR4 1 GB
  };
in

{
  imports = [
    ../generic-aarch64/sd-image.nix
  ];

  system.image.id = "nixos-espressobin-ultra";
  abImage.storeSlotSize = "1G";

  # bubt reads the file from the first partition
  image.repart.partitions."10-esp".contents."/flash-image.bin".source = "${image}/flash-image-ultra.bin";

  system.build.firmware = image;
}
