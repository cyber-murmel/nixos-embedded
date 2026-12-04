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
    avahi = {
      enable = true;
      # also resolve *.local on the board, e.g. an update server in abImage.updateUrl
      nssmdns4 = true;
      publish = {
        enable = true;
        addresses = true;
      };
    };

    # Avahi owns mDNS (UDP 5353); systemd-resolved is on and would answer as well.
    resolved.settings.Resolve.MulticastDNS = false;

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
