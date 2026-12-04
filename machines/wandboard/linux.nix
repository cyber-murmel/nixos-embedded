# Mainline LTS kernel trimmed to the Wandboard (i.MX6 Quad/Dual).
#
# The board is cross compiled anyway (no cache hits), so instead of the NixOS generic
# config with thousands of modules this starts from imx_v6_v7_defconfig, switches off
# the big subsystems a headless board doesn't need, and builds the board drivers in.
# The initrd then needs no modules at all.
{ pkgs, lib }:

let
  kernel = pkgs.linux_6_18.override {
    defconfig = "imx_v6_v7_defconfig";
    enableCommonConfig = false;
    autoModules = false;
    ignoreConfigErrors = true;

    structuredExtraConfig =
      with lib.kernel;
      import ../common/kernel-config.nix { inherit lib; }
      // {
        # not needed on a headless board
        DRM = no;
        SOUND = no;
        MEDIA_SUPPORT = no;
        WLAN = no; # no firmware in the image anyway
        BT = no;
        CAN = no;
        NFC = no;
        FB = no;
        INPUT_JOYSTICK = no;
        INPUT_TOUCHSCREEN = no;
        INPUT_KEYBOARD = no;
        INPUT_MOUSE = no;
        VIRTUALIZATION = no;

        # i.MX6 SoC
        ARCH_MXC = yes;
        SOC_IMX6Q = yes;
        SERIAL_IMX = yes;
        SERIAL_IMX_CONSOLE = yes;
        IMX2_WDT = yes;
        IMX_THERMAL = yes;
        THERMAL = yes;
        CPU_FREQ = yes;
        ARM_IMX6Q_CPUFREQ = yes;
        I2C_IMX = yes;
        SPI_IMX = yes;
        MXC_DEBUG_BOARD = no;

        # Storage: microSD (and eMMC)
        MMC_SDHCI = yes;
        MMC_SDHCI_PLTFM = yes;
        MMC_SDHCI_ESDHC_IMX = yes;
        ATA = yes;
        SATA_AHCI_PLATFORM = yes;
        SATA_AHCI = yes;
        AHCI_IMX = yes;

        # USB
        USB = yes;
        USB_EHCI_HCD = yes;
        USB_EHCI_HCD_PLATFORM = yes;
        USB_CHIPIDEA = yes;
        USB_CHIPIDEA_HOST = yes;
        USB_CHIPIDEA_IMX = yes;
        USB_MXS_PHY = yes;
        USB_STORAGE = yes;

        # Ethernet: FEC + AR8031 PHY
        FEC = yes;
        AT803X_PHY = yes;
      };
  };
in
pkgs.linuxPackagesFor kernel
