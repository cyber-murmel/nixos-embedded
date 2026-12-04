# `nix-shell --run serve-updates` hosts the update packages, see serve-updates.sh.
{
  nixpkgs ? import ./nixpkgs.nix,
}:
let
  pkgs = import nixpkgs { };

  python = pkgs.python3.withPackages (ps: [ ps.rangehttpserver ]);

  serve-updates = pkgs.writeShellApplication {
    name = "serve-updates";
    runtimeInputs = [ python ];
    text = builtins.readFile ./serve-updates.sh;
  };
in
pkgs.mkShell {
  packages = [
    python
    serve-updates
  ];
}
