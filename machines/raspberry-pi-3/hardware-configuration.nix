{ config, pkgs, lib, ... }:

{
  boot.kernelParams = [
    "console=ttyS1,115200n8"
    "console=tty0"
  ];

  # On-board Wi-Fi (brcmfmac, SDIO) of the Pi 3 B, 3 B+ and Zero 2 W (the CM3 has
  # none). The stock kernel has brcmfmac and sdhci-iproc; the mainline DTB
  # (machines/common/raspberry-pi.nix) has the wifi@1 node and its mmc-pwrseq.
  # The firmware is installed zstd compressed, which the kernel can load.
  hardware.firmware = [ pkgs.raspberrypiWirelessFirmware ];
  hardware.wirelessRegulatoryDatabase = true;

  # wpa_supplicant without networks does nothing. Add networks in nixos/custom.nix.
  networking.wireless.enable = lib.mkDefault true;

  # BlueZ for the on-board Bluetooth on the PL011 UART (serdev, hci_uart). The
  # mainline DTB has the node on uart0, and its .hcd firmware comes with the Wi-Fi one.
  hardware.bluetooth.enable = lib.mkDefault true;
  # nixos/minification.nix forces systemPackages; this adds bluetoothctl at the
  # same priority, so the lists merge.
  environment.systemPackages = lib.mkIf config.hardware.bluetooth.enable (
    lib.mkForce [ config.hardware.bluetooth.package ]
  );
}
