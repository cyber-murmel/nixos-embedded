{ modulesPath, ... }:

{
  # Image based appliance: immutable system, no interactive user management.
  imports = [
    (modulesPath + "/profiles/image-based-appliance.nix")
  ];
}
