{ ... }:

{
  # PL011 (qemu virt, many SoCs) and 8250 UARTs, plus the screen
  boot.kernelParams = [
    "console=tty0"
    "console=ttyS0,115200n8"
    "console=ttyAMA0,115200n8"
  ];
}
