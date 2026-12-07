# The NFS root variant of the CoreBoard-1 (netroot.nix), built outside default.nix (which builds the
# images of the machines):
#   nix-build machines/esp32s31-coreboard1/netroot-default.nix -A netroot
# The attributes are those of system.build (netroot, toplevel, ...), with config and pkgs.
{
  nixpkgs ? import ../../nixpkgs.nix,
}:
let
  nixos = import (nixpkgs + "/nixos") {
    configuration = {
      imports = [
        (import ../../image.nix ./.)
        ./netroot.nix
      ];
    };
  };
in
nixos.config.system.build // { inherit (nixos) config pkgs; }
