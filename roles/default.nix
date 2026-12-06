# Roles: reusable sets of packages and services that are picked per machine.
#
# Every directory under roles/ with a default.nix is a role. A machine lists its roles in
# machines/<name>/roles.nix (optional), nixos/custom.nix can add more:
#   { roles = [ "zephyr-hil" ]; }
# Each role module guards its whole configuration with lib.mkIf, because imports cannot
# depend on the configuration.
{ lib, ... }:
let
  dirs = builtins.readDir ./.;
  roleNames = builtins.filter (name: dirs.${name} == "directory" && builtins.pathExists (./. + "/${name}/default.nix")) (
    builtins.attrNames dirs
  );
in
{
  imports = map (name: ./. + "/${name}") roleNames;

  options.roles = lib.mkOption {
    type = lib.types.listOf (lib.types.enum roleNames);
    default = [ ];
    example = [ "zephyr-hil" ];
    description = "The roles of this machine, see roles/.";
  };
}
