{
  roles = [ "zephyr-hil" ];

  # Self-hosted GitHub Actions runner for the esp-sdr-zephyr hardware tests
  # (labels: self-hosted, zephyr-hil). Put a registration token in
  # /var/lib/hil-ci/github-token on the board.
  roleConfig.zephyr-hil.ci.github = {
    enable = true;
    url = "https://github.com/cyber-murmel/esp-sdr-zephyr";
  };

  # Deploying an update needs no password; everything else in sudo still does.
  security.sudo.extraRules = [
    {
      users = [ "nixos" ];
      commands =
        map
          (command: {
            inherit command;
            options = [ "NOPASSWD" ];
          })
          [
            "/run/current-system/sw/bin/updatectl"
            "/run/current-system/sw/bin/reboot"
          ];
    }
  ];

  # USB CDC-NCM link to the ESP32-S31 board, which mounts its root over NFS.
  roleConfig.zephyr-hil.usbNetworks.s31 = {
    mac = "02:53:31:00:00:01";
    address = "10.31.0.1/24";
    nfsExports = [ "/srv/s31 10.31.0.2(rw,no_root_squash,no_subtree_check,insecure)" ];
  };
}
