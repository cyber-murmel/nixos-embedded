# Plain `nix-build` builds all machines into one result:
#   result/images/<machine>/    the image to flash
#   result/updates/<image id>/  its sysupdate package, see serve-updates.sh
# There is also one attribute per machine: `nix-build -A <machine>` builds only its
# image. Each attribute is the image derivation with pkgs, system and config
# attached, e.g. -A <machine>.config.system.build.sysupdate-package.
{
  nixpkgs ? import ./nixpkgs.nix,
}:
let
  pkgs = import nixpkgs { };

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
      nixos = import (nixpkgs + "/nixos") {
        configuration = import ./image.nix (machinesDir + "/${name}");
      };
    in
    nixos.config.system.build.sdImage
    // {
      inherit (nixos) pkgs system config;
    };

  dirs = builtins.readDir machinesDir;

  machines = builtins.listToAttrs (
    map (name: {
      inherit name;
      value = build name;
    }) (builtins.filter (name: isMachine name dirs.${name}) (builtins.attrNames dirs))
  );

  # updates/ is laid out like the default abImage.updateUrl.
  entries = builtins.concatMap (
    name:
    let
      machine = machines.${name};
    in
    [
      {
        name = "images/${name}";
        path = "${machine}/sd-image";
      }
      {
        name = "updates/${machine.config.system.image.id}";
        path = machine.config.system.build.sysupdate-package;
      }
    ]
  ) (builtins.attrNames machines);
in
pkgs.linkFarm "nixos-arm-images" entries // machines
