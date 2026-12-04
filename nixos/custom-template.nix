{ config, ... }:
{
  abImage.updateUrl = "http://<this-pc>.local:8000/${config.system.image.id}";

  users.users.nixos.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAA..."
  ];

  networking.wireless = {
    enable = true;
    networks = {
      myRouterSSID = {
        psk = "myRouterPassword";
      };
    };
  };
}
