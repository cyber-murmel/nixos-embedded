# One attribute per machine: `nix-build -A <machine>` builds its image, plain
# `nix-build` builds all of them. Each attribute is the image derivation with
# pkgs, system and config attached, e.g. -A <machine>.config.system.build.sysupdate-package.
let
  machinesDir = ./machines;

  # Every directory under machines/ with a hardware-configuration.nix is a machine,
  # except the generic-* bases, which other machines import.
  isMachine =
    name: type:
    type == "directory"
    && builtins.substring 0 8 name != "generic-"
    && builtins.pathExists (machinesDir + "/${name}/hardware-configuration.nix");

  build =
    name:
    let
      nixos = import <nixpkgs/nixos> {
        configuration = import ./image.nix (machinesDir + "/${name}");
      };
    in
    nixos.config.system.build.sdImage
    // {
      inherit (nixos) pkgs system config;
    };

  dirs = builtins.readDir machinesDir;
in
builtins.listToAttrs (
  map (name: {
    inherit name;
    value = build name;
  }) (builtins.filter (name: isMachine name dirs.${name}) (builtins.attrNames dirs))
)
