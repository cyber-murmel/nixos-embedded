# The nixpkgs everything is built with: a revision of nixos-26.05-small. To update it,
# put the new revision and hash here:
#   git ls-remote https://github.com/NixOS/nixpkgs nixos-26.05-small
#   nix-prefetch-url --unpack --name source https://github.com/NixOS/nixpkgs/archive/<rev>.tar.gz
builtins.fetchTarball {
  name = "source";
  url = "https://github.com/NixOS/nixpkgs/archive/c12f8c6705fcffc250c6d1f2b847ae9174567e4e.tar.gz";
  sha256 = "13bk46jyxywhanv61ww8xgps37qzzvs405rsmcvgdym2baq5c7y1";
}
