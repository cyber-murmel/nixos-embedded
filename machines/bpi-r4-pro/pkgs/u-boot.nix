# frank-w's U-Boot for the BPI-R4 Pro (SD card), with UEFI enabled so that it
# can start systemd-boot. frank-w's own builds have EFI_LOADER disabled.
{
  buildUBoot,
  fetchFromGitHub,
  xxd,
}:

(buildUBoot {
  version = "2026.04-bpi-2760d50";

  src = fetchFromGitHub {
    owner = "frank-w";
    repo = "u-boot";
    rev = "2760d5001537cfdd5ce38a0e1d1707e2f58b0e04"; # branch 2026-04-bpi
    sha256 = "0rm52qg9ib2v27pwrhb981di5hq6j8znhkir6n0wb480vj02d2dw";
  };

  defconfig = "mt7988a_bpir4pro_sd_defconfig";

  extraConfig = ''
    CONFIG_EFI_LOADER=y
    CONFIG_CMD_BOOTEFI=y
    CONFIG_BOOTSTD=y
    CONFIG_BOOTSTD_FULL=y
    CONFIG_BOOTMETH_EFILOADER=y
    CONFIG_CMD_BOOTFLOW=y
    CONFIG_EFI_PARTITION=y
    CONFIG_PARTITION_TYPE_GUID=y
    CONFIG_FS_FAT=y
  '';

  # The default environment comes from uEnv_r4.txt
  # (CONFIG_ENV_USE_DEFAULT_ENV_TEXT_FILE), so bootcmd is set there: try UEFI
  # boot from the SD card first, then fall back to frank-w's boot menu.
  preConfigure = ''
    sed -i \
      -e 's/^bootdelay=.*/bootdelay=2/' \
      -e 's/^bootcmd=.*/bootcmd=bootflow scan -lb; bootmenu/' \
      uEnv_r4.txt
    cat >> uEnv_r4.txt <<'EOF'

    boot_targets=mmc0
    kernel_addr_r=0x50000000
    ramdisk_addr_r=0x60000000
    fdt_addr_r=0x4f000000
    scriptaddr=0x4fe00000
    pxefile_addr_r=0x4fd00000
    fdtfile=mediatek/mt7988a-bananapi-bpi-r4-pro-8x.dtb
    bootmenu_5=Boot NixOS (UEFI).=bootflow scan -lb
    EOF
    grep -q '^bootcmd=bootflow' uEnv_r4.txt
  '';

  filesToInstall = [
    "u-boot.bin"
    ".config"
  ];
}).overrideAttrs (old: {
  # Needed to embed the text file default environment.
  nativeBuildInputs = old.nativeBuildInputs ++ [ xxd ];
})
