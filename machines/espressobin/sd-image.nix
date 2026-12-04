# Globalscale ESPRESSObin (Marvell Armada 3720): A/B image, see machines/common/ab-image.nix.
#
# The Armada 3720 Boot ROM can't boot from microSD: the U-Boot + TF-A images are put on the
# ESP and written to SPI NOR once with `bubt` (see README). That (mainline) U-Boot then starts
# systemd-boot from the ESP through UEFI.
{ config, pkgs, lib, ... }:

let
  fw = import ./firmware.nix { inherit pkgs; };

  # One SPI image per RAM configuration (A3700-utils DDR_TOPOLOGY); the wrong one won't boot.
  variants = [
    { name = "ddr3-1g-1cs"; ddrTopology = 4; } # v5 and older
    { name = "ddr3-1g-2cs"; ddrTopology = 2; } # v5 and older
    { name = "ddr3-2g";     ddrTopology = 7; } # v5 and older
    { name = "ddr4-1g";     ddrTopology = 5; } # v7
    { name = "ddr4-2g";     ddrTopology = 6; } # v7
  ];
  images = map (v: fw.mkFlashImage (v // { defconfig = "mvebu_espressobin-88f3720_defconfig"; })) variants;

  # Board revisions: v5/v7, with and without eMMC. U-Boot names the right one in `fdtfile`.
  dtbs = map (v: "marvell/armada-3720-espressobin${v}.dtb") [ "" "-emmc" "-v7" "-v7-emmc" ];
  dtbDir = config.hardware.deviceTree.package;
in

{
  imports = [
    ../generic-aarch64/sd-image.nix
  ];

  system.image.id = "nixos-espressobin";
  abImage.storeSlotSize = "1G";

  image.repart.partitions."10-esp".contents =
    # bubt reads the files from the first partition
    lib.listToAttrs (lib.zipListsWith (v: img: lib.nameValuePair "/flash-image-${v.name}.bin" {
      source = "${img}/flash-image-${v.name}.bin";
    }) variants images)
    # U-Boot loads dtb/<fdtfile> from the ESP and passes it to systemd-boot
    // lib.genAttrs (map (d: "/dtb/${d}") dtbs) (d: { source = "${dtbDir}/${lib.removePrefix "/dtb/" d}"; });

  # The UKI carries all variants; systemd-stub picks the one whose `compatible` matches the
  # DTB U-Boot loaded, so DTB fixes are updated together with the kernel.
  boot.uki.settings.UKI.DeviceTreeAuto = lib.concatMapStringsSep " " (d: "${dtbDir}/${d}") dtbs;

  system.build.firmware = pkgs.symlinkJoin {
    name = "espressobin-firmware";
    paths = images;
  };
}
