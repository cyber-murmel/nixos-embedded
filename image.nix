# NixOS configuration of the image for one machine directory (machines/<name>).
machine:
{ lib, ... }:
{
  # One hostname per machine (<directory name>.local with Avahi), nixos/custom.nix can override.
  networking.hostName = lib.mkDefault (baseNameOf machine);

  imports = [
    (machine + "/sd-image.nix")
    (machine + "/hardware-configuration.nix")
    ./nixos/configuration.nix
    ./roles
  ]
  ++ lib.optionals (builtins.pathExists (machine + "/roles.nix")) [ (machine + "/roles.nix") ];
}
