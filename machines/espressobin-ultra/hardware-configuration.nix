{ ... }:

{
  # kernel, UART console and initrd settings as on the ESPRESSObin
  imports = [ ../espressobin/hardware-configuration.nix ];

  # embedded in the UKI
  hardware.deviceTree.name = "marvell/armada-3720-espressobin-ultra.dtb";
}
