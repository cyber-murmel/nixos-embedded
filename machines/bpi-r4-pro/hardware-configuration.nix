{ bpi, ... }:

{
  # Native aarch64 system: built through binfmt emulation with cache hits from
  # cache.nixos.org. Only kernel, U-Boot and ATF are cross compiled.
  nixpkgs.hostPlatform = "aarch64-linux";

  boot = {
    kernelPackages = bpi.kernelPackages;
    # Everything needed to reach the rootfs is built into the kernel.
    initrd.includeDefaultModules = false;
    kernelParams = [
      "console=ttyS0,115200"
      "earlycon=uart8250,mmio32,0x11000000"
    ];
  };

  # The UKI embeds this DTB (boot.uki defaults to hardware.deviceTree.name).
  # The -sd overlay enables the microSD controller; it is mutually exclusive
  # with the -emmc overlay, matching the board's boot switch.
  hardware.deviceTree = {
    enable = true;
    name = "mediatek/mt7988a-bananapi-bpi-r4-pro-8x.dtb";
    filter = "mt7988a-bananapi-bpi-r4-pro-8x.dtb";
    overlays = [
      {
        name = "bpi-r4-pro-sd";
        dtboFile = "${bpi.kernel}/dtbs/mediatek/mt7988a-bananapi-bpi-r4-pro-sd.dtbo";
      }
    ];
  };

  hardware.firmware = [ bpi.firmware ];
}
