# frank-w's BPI-Router-Linux (6.18 LTS) – the reference kernel for the BPI-R4 Pro
# (Ethernet/SFP/Aeonsemi PHY support that is not fully upstream yet).
{
  lib,
  buildLinux,
  fetchFromGitHub,
  firmware,
  ... # linuxPackagesFor overrides the kernel with e.g. `features`
}@args:

let
  version = "6.18.53";
in
buildLinux (removeAttrs args [ "lib" "buildLinux" "fetchFromGitHub" "firmware" ] // {
  inherit version;
  modDirVersion = "${version}-bpi-r4"; # CONFIG_LOCALVERSION in the defconfig

  src = fetchFromGitHub {
    owner = "frank-w";
    repo = "BPI-Router-Linux";
    rev = "e69eb61a1523c5e993803c05a42c55c7576b07d3"; # branch 6.18-main
    sha256 = "09qnw6777606yy1vsd7qigp1jwpwkb6nr9k7hyhkfhfmklwhhpm8";
  };

  defconfig = "mt7988a_bpi-r4_defconfig";

  # Start from the board defconfig instead of the NixOS generic config and only
  # add what NixOS/systemd need. autoModules would turn on thousands of modules.
  enableCommonConfig = false;
  autoModules = false;
  ignoreConfigErrors = true;

  structuredExtraConfig = import ../../common/kernel-config.nix { inherit lib; } // (with lib.kernel; {
    # Firmware the built-in PHY drivers request before the rootfs is mounted
    # (no quotes: the config generator passes the value to Kconfig verbatim)
    EXTRA_FIRMWARE = freeform (toString firmware.files);
    EXTRA_FIRMWARE_DIR = freeform "${firmware}/lib/firmware";
    AS21XXX_PHY = yes;
    MEDIATEK_2P5GE_PHY = yes;

    MMC_MTK = yes;
    BLK_DEV_NVME = yes;
  });

  extraMeta.platforms = [ "aarch64-linux" ];
})
