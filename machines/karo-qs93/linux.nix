# Ka-Ro's i.MX93 vendor kernel, built like the vendor kernels of nixos-hardware (see
# machines/imx93-evk), with the options of the A/B image.
# `args` also carries what linuxPackagesFor passes through `override`, such as `features`.
{
  pkgs,
  lib,
  nixos-hardware,
  ...
}@args:

let
  dir = "arch/arm64/boot/dts/freescale";

  # Only this board's device tree, one DTB with the baseboard overlays applied. It replaces
  # the vendor list: Ka-Ro's tree has .dts files of other boards which do not compile.
  dtbMakefile = pkgs.writeText "freescale-dts-makefile" ''
    DTC_FLAGS_imx93-qs93-5210 := -@
    imx93-qs93-5210-qsbase93-dtbs := imx93-qs93-5210.dtb imx93-qs93-eqos-lan8710.dtbo \
      imx93-qs93-fec-lan8710.dtbo imx93-karo-gpu.dtbo
    dtb-$(CONFIG_ARCH_MXC) += imx93-qs93-5210-qsbase93.dtb
  '';

  # Without these the board does not boot or has no network. The builder of nixos-hardware
  # ignores options which do not stick (ignoreConfigErrors), so they are checked below.
  required = [
    "SERIAL_FSL_LPUART"
    "SERIAL_FSL_LPUART_CONSOLE"
    "PINCTRL_IMX93"
    "CLK_IMX93"
    "GPIO_VF610"
    "MMC_BLOCK"
    "MMC_SDHCI_ESDHC_IMX"
    "I2C_IMX_LPI2C"
    "REGULATOR_FIXED_VOLTAGE"
    "REGULATOR_PCA9450"
    "IMX7ULP_WDT"
    "STMMAC_ETH"
    "STMMAC_PLATFORM"
    "DWMAC_IMX8"
    "FEC"
    "SMSC_PHY"
    "EXT4_FS"
    "EROFS_FS"
    "SQUASHFS"
  ];

  kernel =
    (pkgs.callPackage "${nixos-hardware}/nxp/common/bsp/imx-linux-builder.nix" (
      removeAttrs args [ "nixos-hardware" ]
      // {
        # handed through to buildLinux
        structuredExtraConfig =
          with lib.kernel;
          lib.mapAttrs (_: lib.mkForce) (
            import ../common/kernel-config.nix { inherit lib; }
            // {
              # i.MX93 and QS93-5210: console, microSD/eMMC, GPIOs, PMIC, watchdog, fuses (MAC)
              SERIAL_FSL_LPUART = yes;
              SERIAL_FSL_LPUART_CONSOLE = yes;
              MMC_SDHCI = yes;
              MMC_SDHCI_PLTFM = yes;
              MMC_SDHCI_ESDHC_IMX = yes;
              PINCTRL_IMX93 = yes;
              CLK_IMX93 = yes;
              GPIO_VF610 = yes;
              I2C_IMX_LPI2C = yes;
              REGULATOR_FIXED_VOLTAGE = yes;
              REGULATOR_PCA9450 = yes;
              WATCHDOG = yes;
              IMX7ULP_WDT = yes;
              NVMEM_IMX_OCOTP_ELE = yes;

              # two RMII ports with LAN8710 PHYs
              STMMAC_ETH = yes;
              STMMAC_PLATFORM = yes;
              DWMAC_IMX8 = yes;
              FEC = yes;
              SMSC_PHY = yes;
            }
          );
      }
    ))
      {
        pname = "linux-karo-qs93";
        version = "6.6.52";
        defconfig = "imx_v8_defconfig";

        src = pkgs.fetchFromGitHub {
          owner = "karo-electronics";
          repo = "karo-tx-linux";
          rev = "75b47aa2bad42709d81ed503aba520adab62c80e";
          sha256 = "0cgvh2gnaxg4xj6wqcr4kq93ad06qrkh5chxfrc8pd4zpf88jasr";
        };

        kernelPatches = [
          {
            name = "qs93-5210-qsbase93-dtb";
            patch = ./linux-qs93-qsbase93.patch;
          }
        ];
      };
in
kernel.overrideAttrs (old: {
  postPatch = (old.postPatch or "") + ''
    cp ${dtbMakefile} ${dir}/Makefile
  '';

  postConfigure = (old.postConfigure or "") + ''
    for option in ${toString required}; do
      if ! grep -qx "CONFIG_$option=y" "$buildRoot/.config"; then
        echo "CONFIG_$option is not built in" >&2
        exit 1
      fi
    done
  '';
})
