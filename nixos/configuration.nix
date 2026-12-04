{ config, lib, ... }:
{
  imports = [
    ./minification.nix
    ./appliance.nix
  ]
  ++ lib.optionals (builtins.pathExists ./custom.nix) [ ./custom.nix ];

  users = {
    users.nixos = {
      isNormalUser = true;
      # Default login until nixos/custom.nix sets a password hash (an
      # initialPassword would override it on the immutable appliance).
      initialPassword = lib.mkIf (
        config.users.users.nixos.hashedPassword == null
        && config.users.users.nixos.hashedPasswordFile == null
      ) "nixos";
      # sudo for updatectl; busybox ash as login shell (no bashInteractive)
      extraGroups = [ "wheel" ];
      shell = "/run/current-system/sw/bin/ash";
    };
  };

  environment.shells = [ "/run/current-system/sw/bin/ash" ];

  services = {
    openssh = {
      enable = true;
      settings.PasswordAuthentication =
        config.users.users.nixos.openssh.authorizedKeys.keys == [ ]
        && config.users.users.nixos.openssh.authorizedKeys.keyFiles == [ ];
    };
  };

  # Must stay fixed; do not follow the nixpkgs release.
  system.stateVersion = "26.05";
}
