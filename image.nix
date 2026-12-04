# NixOS configuration of the image for one machine directory (machines/<name>).
machine:
{ ... }:
{
  imports = [
    (machine + "/sd-image.nix")
    (machine + "/hardware-configuration.nix")
    ./nixos/configuration.nix
  ];
}
