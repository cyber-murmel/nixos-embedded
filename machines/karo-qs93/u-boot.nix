# Ka-Ro's U-Boot for the QS93-5210 on QSBASE93, with UEFI enabled. It is not installed
# in eMMC: the factory U-Boot reads it raw from the microSD card and enters it with `go`
# (see README). It then starts systemd-boot from the ESP of that card.
{ pkgs }:

let
  inherit (pkgs) lib;

  # Options on top of Ka-Ro's qs93-5210_noenv_defconfig (no display).
  config = {
    # UEFI
    EFI_LOADER = "y";
    CMD_BOOTEFI = "y";
    EFI_PARTITION = "y";
    PARTITION_TYPE_GUID = "y";
    USE_BOOTCOMMAND = "y";
    BOOTCOMMAND = ''"load mmc 1:2 0x80400000 EFI/BOOT/BOOTAA64.EFI && bootefi 0x80400000 ''${fdtcontroladdr}"'';
    BOOTDELAY = "2";

    # Built-in environment only: never read or write the one in eMMC.
    ENV_IS_NOWHERE = "y";
    ENV_IS_IN_MMC = "n";
    USE_DEFAULT_ENV_FILE = "n";
    # Ka-Ro's "noenv" variant resets the environment late, which drops fdtcontroladdr.
    KARO_UBOOT_DEFAULT = "y";

    # Nothing that writes to eMMC (the eMMC controller is disabled in the DTS, too).
    SUPPORT_EMMC_BOOT = "n";
    USB_FUNCTION_FASTBOOT = "n";
    CMD_USB_MASS_STORAGE = "n";
    USB_GADGET = "n";
    CMD_EXT4_WRITE = "n";
    CMD_ERASEENV = "n";

    # The factory U-Boot hands over a running watchdog (wdog3): keep servicing it.
    # Linux does not keep it running: the imx7ulp_wdt driver reprograms it disabled when
    # it probes, and it stays off unless something opens /dev/watchdog.
    WDT = "y";
    WATCHDOG = "y";
    WATCHDOG_AUTOSTART = "y";
    WATCHDOG_TIMEOUT_MSECS = "40000";
    CMD_WDT = "y";

    # The DTB for Linux comes from the UKI; U-Boot's board fixups are meant for Ka-Ro's.
    OF_BOARD_SETUP = "n";
  };

  line =
    name: value: if value == "n" then "# CONFIG_${name} is not set" else "CONFIG_${name}=${value}";
in
pkgs.buildUBoot {
  version = "2022.04-karo-3805432";

  src = pkgs.fetchFromGitHub {
    owner = "karo-electronics";
    repo = "karo-tx-uboot";
    rev = "380543278410bbf04264d80a3bfbe340b8e62439";
    sha256 = "0d4db3ds182q1ar90p2a72ixylpj6rbjkkbg1icna4l9438g80qy";
  };

  defconfig = "qs93-5210_noenv_defconfig";
  extraPatches = [ ./u-boot-chainload.patch ];

  extraConfig = lib.concatStrings (lib.mapAttrsToList (n: v: line n v + "\n") config);

  # Resolve the dependencies of the options above, and fail if one of them did not stick.
  postConfigure = ''
    make olddefconfig CROSS_COMPILE=${pkgs.stdenv.cc.targetPrefix}
    ${lib.concatStrings (
      lib.mapAttrsToList (
        n: v:
        if v == "n" then
          "if grep -q '^CONFIG_${n}=' .config; then echo 'CONFIG_${n} is still set' >&2; exit 1; fi\n"
        else
          "grep -qxF ${lib.escapeShellArg (line n v)} .config || { echo 'CONFIG_${n} is not ${
            if v == "y" then "set" else "as requested"
          }' >&2; exit 1; }\n"
      ) config
    )}
  '';

  # Only U-Boot proper: no SPL, DDR firmware or boot container.
  buildFlags = [ "u-boot.bin" ];

  filesToInstall = [
    "u-boot.bin"
    "dts/dt.dtb" # control DTB, already part of u-boot.bin
    ".config"
  ];

  extraMeta.platforms = [ "aarch64-linux" ];
}
