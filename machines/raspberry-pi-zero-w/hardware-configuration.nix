{ config, pkgs, lib, ... }:

{
  boot.kernelPackages = import ./linux.nix { inherit pkgs lib; };
  # serial only: the trimmed kernel has no display, so tty0 would be a dummy console
  boot.kernelParams = [ "console=ttyS1,115200n8" ];

  # needed for wlan0 to work (https://github.com/NixOS/nixpkgs/issues/115652)
  hardware.firmware = with pkgs; [
    raspberrypiWirelessFirmware
  ];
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
