{ ... }:

{
  # Image based appliance: immutable system, no interactive user management.
  imports = [
    <nixpkgs/nixos/modules/profiles/image-based-appliance.nix>
  ];
}
