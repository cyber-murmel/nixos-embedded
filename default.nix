# Plain `nix-build` builds all machines into one result:
#   result/images/<machine>/    the image to flash
#   result/updates/<image id>/  its sysupdate package, see serve-updates.sh
# There is also one attribute per machine: `nix-build -A <machine>` builds only its
# image. Each attribute is the image derivation with pkgs, system and config
# attached, e.g. -A <machine>.config.system.build.sysupdate-package.
# The ciMatrix attribute lists the machines and their runners for the CI.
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

  # The build jobs of .github/workflows/build.yml, to be evaluated on x86_64.
  # Machines with a native aarch64 userspace would need emulation there, so they
  # run on an arm runner. The others are cross compiled.
  ciMatrix = map (name: {
    machine = name;
    runner =
      if machines.${name}.config.nixpkgs.buildPlatform.system == "aarch64-linux" then
        "ubuntu-24.04-arm"
      else
        "ubuntu-24.04";
  }) (builtins.attrNames machines);
in
pkgs.linkFarm "nixos-arm-images" entries // machines // { inherit ciMatrix; }
