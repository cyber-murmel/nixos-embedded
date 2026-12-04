# Mainline LTS kernel trimmed to the Marvell Armada 3720 (ESPRESSObin, ESPRESSObin Ultra).
#
# The board is cross compiled anyway (no cache hits), so instead of the NixOS generic
# config with thousands of modules this starts from the arm64 defconfig, switches off
# every other SoC platform and the big subsystems a headless board doesn't need, and
# builds the board drivers in. The initrd then needs no modules at all.
{ pkgs, lib }:

let
  otherPlatforms = [
    "ACTIONS" "AIROHA" "SUNXI" "ALPINE" "APPLE" "ARTPEC" "AXIADO" "BCM2835" "BCM_IPROC"
    "BCMBCA" "BRCMSTB" "BERLIN" "BITMAIN" "BLAIZE" "CIX" "EXYNOS" "K3" "LG1K" "HISI"
    "KEEMBAY" "MEDIATEK" "MESON" "MICROCHIP" "LAN969X" "SPARX5" "MMP" "LAYERSCAPE" "MXC"
    "S32" "MA35" "NPCM" "PENSANDO" "QCOM" "REALTEK" "RENESAS" "ROCKCHIP" "SEATTLE"
    "INTEL_SOCFPGA" "SOPHGO" "STM32" "SYNQUACER" "TEGRA" "TESLA_FSD" "SPRD" "THUNDER"
    "THUNDER2" "UNIPHIER" "VEXPRESS" "VISCONTI" "XGENE" "ZYNQMP"
  ];

  kernel = pkgs.linux_6_18.override {
    defconfig = "defconfig";
    enableCommonConfig = false;
    autoModules = false;
    ignoreConfigErrors = true;

    structuredExtraConfig =
      with lib.kernel;
      import ../common/kernel-config.nix { inherit lib; }
      // lib.genAttrs (map (p: "ARCH_${p}") otherPlatforms) (_: no)
      // {
        ARCH_MVEBU = yes;

        # not needed on a headless board
        DRM = no;
        SOUND = no;
        MEDIA_SUPPORT = no;
        WLAN = no; # no firmware in the image anyway
        BT = no;
        CAN = no;
        NFC = no;
        INPUT_JOYSTICK = no;
        INPUT_TOUCHSCREEN = no;
        VIRTUALIZATION = no;

        # Armada 3720 SoC
        ARMADA_37XX_CLK = yes;
        PINCTRL_ARMADA_37XX = yes;
        ARMADA_37XX_WATCHDOG = yes;
        ARMADA_37XX_RWTM_MBOX = yes;
        ARM_ARMADA_37XX_CPUFREQ = yes;
        SERIAL_MVEBU_UART = yes;
        SERIAL_MVEBU_CONSOLE = yes;
        PHY_MVEBU_A3700_COMPHY = yes;
        PHY_MVEBU_A3700_UTMI = yes;
        I2C_PXA = yes;
        SPI_ARMADA_3700 = yes;
        MTD_SPI_NOR = yes;
        CRYPTO_DEV_SAFEXCEL = module;
        PCI_AARDVARK = yes;

        # Storage: microSD/eMMC, SATA, USB
        MMC_SDHCI = yes;
        MMC_SDHCI_PLTFM = yes;
        MMC_SDHCI_XENON = yes;
        ATA = yes;
        SATA_AHCI_PLATFORM = yes;
        AHCI_MVEBU = yes;
        USB = yes;
        USB_XHCI_HCD = yes;
        USB_XHCI_PLATFORM = yes;
        USB_XHCI_MVEBU = yes;
        USB_EHCI_HCD = yes;
        USB_EHCI_HCD_ORION = yes;
        USB_STORAGE = yes;

        # Ethernet: mvneta + 88E6341 (Topaz) switch
        MVNETA = yes;
        MVMDIO = yes;
        MARVELL_PHY = yes;
        NET_DSA = module; # =y would need BRIDGE and HSR built in
        NET_DSA_MV88E6XXX = module;
        NET_DSA_TAG_DSA = module;
        NET_DSA_TAG_EDSA = module;
        BRIDGE = module;
        VLAN_8021Q = module;
      };
  };
in
pkgs.linuxPackagesFor kernel
