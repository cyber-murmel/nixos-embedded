{ ... }:

{
  boot = {
    # debug UART runs at 1.5 Mbaud
    kernelParams = [ "console=ttyS2,1500000n8" ];

    initrd.availableKernelModules = [ "dw_mmc_rockchip" ];
  };

  # embedded in the UKI
  hardware.deviceTree.name = "rockchip/rk3328-roc-cc.dtb";
}
