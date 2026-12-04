# Raspberry Pi boot partition for the A/B image (machines/common/ab-image.nix).
#
# The Pi boot ROM / bootcode.bin only reads MBR disks, so the store versions are
# files on the root file system (abImage.slots = "file"). Boot chain:
#   firmware (start.elf, config.txt) -> U-Boot -> systemd-boot -> UKI
# U-Boot loads the mainline DTB named by its `fdtfile` from the ESP's dtb/ directory;
# the UKI carries the same DTBs, systemd-stub picks the matching (updated) one.
{ config, pkgs, lib, ... }:

let
  cfg = config.raspberryPi;
  fw = "${pkgs.raspberrypifw}/share/raspberrypi/boot";
  dtbDir = config.hardware.deviceTree.package;
in
{
  options.raspberryPi = {
    uboot = lib.mkOption {
      type = lib.types.package;
      description = "U-Boot started by the firmware (u-boot.bin).";
    };
    configTxt = lib.mkOption {
      type = lib.types.lines;
      description = "Firmware configuration (config.txt).";
    };
    firmwareDtbs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "Firmware (downstream) DTBs, which the firmware hands to U-Boot.";
    };
    dtbs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "Mainline DTBs, as U-Boot names them in `fdtfile`.";
    };
  };

  config = {
    # The default ESP size (256M) has to hold two UKIs beside the firmware.
    abImage.slots = "file";

    raspberryPi.configTxt = lib.mkBefore ''
      kernel=u-boot.bin

      # U-Boot needs this to work, regardless of whether UART is actually used or not.
      enable_uart=1

      # Prevent the firmware from smashing the framebuffer setup done by the mainline kernel
      # when attempting to show low-voltage or overtemperature warnings.
      avoid_warnings=1
    '';

    image.repart.partitions."10-esp".contents =
      {
        "/bootcode.bin".source = "${fw}/bootcode.bin";
        "/start.elf".source = "${fw}/start.elf";
        "/fixup.dat".source = "${fw}/fixup.dat";
        "/overlays".source = "${fw}/overlays";
        "/config.txt".source = pkgs.writeText "config.txt" cfg.configTxt;
        "/u-boot.bin".source = "${cfg.uboot}/u-boot.bin";
      }
      // lib.genAttrs (map (d: "/${d}") cfg.firmwareDtbs) (d: { source = "${fw}${d}"; })
      // lib.genAttrs (map (d: "/dtb/${d}") cfg.dtbs) (d: { source = "${dtbDir}/${lib.removePrefix "/dtb/" d}"; });

    boot.uki.settings.UKI.DeviceTreeAuto = lib.concatMapStringsSep " " (d: "${dtbDir}/${d}") cfg.dtbs;
  };
}
