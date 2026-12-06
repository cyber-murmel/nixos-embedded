{
  roles = [ "zephyr-hil" ];

  # Self-hosted GitHub Actions runner for the esp-sdr-zephyr hardware tests
  # (labels: self-hosted, zephyr-hil). Put a registration token in
  # /var/lib/hil-ci/github-token on the board.
  roleConfig.zephyr-hil.ci.github = {
    enable = true;
    url = "https://github.com/cyber-murmel/esp-sdr-zephyr";
  };
}
