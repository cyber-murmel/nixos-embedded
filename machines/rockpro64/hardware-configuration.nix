{ ... }:

{
  boot = {
    # debug UART runs at 1.5 Mbaud
    kernelParams = [ "console=ttyS2,1500000n8" ];

    initrd.availableKernelModules = [
      "sdhci_of_arasan" # eMMC
      "dw_mmc_rockchip" # SD slot
    ];
  };

  # embedded in the UKI
  hardware.deviceTree.name = "rockchip/rk3399-rockpro64.dtb";
}
