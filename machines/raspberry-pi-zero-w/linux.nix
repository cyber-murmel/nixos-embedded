# Mainline LTS kernel trimmed to the Raspberry Pi Zero W (BCM2835, armv6l).
#
# The board is cross compiled anyway (no cache hits), so instead of the NixOS generic
# config with thousands of modules this starts from bcm2835_defconfig, switches off
# the big subsystems a headless board doesn't need, and builds the board drivers in.
# Only Wi-Fi and Bluetooth stay modules. The initrd then needs no modules at all.
{ pkgs, lib }:

let
  kernel = pkgs.linux_6_18.override {
    defconfig = "bcm2835_defconfig";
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
        FB = no;
        CAN = no;
        NFC = no;
        INPUT_JOYSTICK = no;
        INPUT_TOUCHSCREEN = no;
        INPUT_KEYBOARD = no;
        INPUT_MOUSE = no;
        VIRTUALIZATION = no;

        MISC_FILESYSTEMS = yes; # not in bcm2835_defconfig, parent of squashfs and erofs

        # UEFI on arm32 (U-Boot)
        AUTO_ZRELADDR = yes;

        # BCM2835 SoC
        ARCH_BCM2835 = yes;
        SERIAL_8250 = yes;
        SERIAL_8250_CONSOLE = yes;
        SERIAL_8250_BCM2835AUX = yes;
        SERIAL_AMBA_PL011 = yes;
        SERIAL_AMBA_PL011_CONSOLE = yes;
        BCM2835_WDT = yes;
        THERMAL = yes;
        BCM2835_THERMAL = yes;

        # Storage: microSD
        MMC_SDHCI = yes;
        MMC_SDHCI_PLTFM = yes;
        MMC_SDHCI_IPROC = yes;
        MMC_BCM2835 = yes;

        # USB (dwc2 in OTG mode, gadget possible)
        USB = yes;
        USB_DWC2 = yes;
        USB_DWC2_DUAL_ROLE = yes;
        USB_STORAGE = yes;
        USB_GADGET = yes;

        # Wi-Fi (firmware: raspberrypiWirelessFirmware) and Bluetooth
        CFG80211 = module;
        MAC80211 = module;
        WLAN = yes;
        WLAN_VENDOR_BROADCOM = yes;
        BRCMUTIL = module;
        BRCMFMAC = module;
        BRCMFMAC_SDIO = yes;
        BT = module;
        BT_HCIUART = module;
        BT_HCIUART_BCM = yes;
      };
  };
in
pkgs.linuxPackagesFor kernel
