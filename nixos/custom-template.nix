{ ... }:
{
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
