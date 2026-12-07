{
  config,
  lib,
  pkgs,
  ...
}:
let
  # USB SDR streaming on the ROC (rtl88xx work): trade power for latency.
  # Takes exactly one fixed argument, so the NOPASSWD sudo rule below cannot be
  # used for arbitrary writes.
  usbStreamTune = pkgs.writeShellApplication {
    name = "usb-stream-tune";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
    ];
    text = ''
      set -u
      usage() {
        echo "usage: usb-stream-tune on|off|status" >&2
        exit 2
      }
      [ "$#" -eq 1 ] || usage

      xhci_irqs() {
        grep xhci-hcd /proc/interrupts | cut -d: -f1 | tr -d ' ' || true
      }

      apply() {
        gov=$1 idle=$2 aff=$3 mb=$4
        for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
          [ -e "$f" ] && echo "$gov" > "$f"
        done
        for f in /sys/devices/system/cpu/cpu*/cpuidle/state1/disable; do
          [ -e "$f" ] && echo "$idle" > "$f"
        done
        for irq in $(xhci_irqs); do
          echo "$aff" > "/proc/irq/$irq/smp_affinity"
        done
        echo "$mb" > /sys/module/usbcore/parameters/usbfs_memory_mb
      }

      case "$1" in
        on) apply performance 1 4 1024 ;;
        off) apply schedutil 0 f 16 ;;
        status)
          for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor             /sys/devices/system/cpu/cpu*/cpuidle/state1/disable; do
            [ -e "$f" ] && echo "$f: $(cat "$f")"
          done
          for irq in $(xhci_irqs); do
            echo "irq $irq smp_affinity: $(cat "/proc/irq/$irq/smp_affinity")"
          done
          echo "usbfs_memory_mb: $(cat /sys/module/usbcore/parameters/usbfs_memory_mb)"
          ;;
        *) usage ;;
      esac
    '';
  };
in
{
  roles = [ "hil" ];

  # Self-hosted GitHub Actions runner for the esp-sdr-zephyr hardware tests
  # (labels: self-hosted, hil). Put a registration token in
  # /var/lib/hil-ci/github-token on the board.
  roleConfig.hil.ci.github = {
    enable = true;
    url = "https://github.com/cyber-murmel/esp-sdr-zephyr";
  };

  # Deploying an update needs no password; everything else in sudo still does.
  # updatectl only downloads; `sudo systemd-sysupdate update` installs the
  # pending version (sudo matches the resolved store path, hence the exact one).
  # USB SDR streaming on the ROC (rtl88xx work): usb-stream-tune on|off|status.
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
            "${config.systemd.package}/lib/systemd/systemd-sysupdate"
            "${usbStreamTune}/bin/usb-stream-tune"
            # sudo does not equate the profile symlinks with the store paths
            "/run/current-system/sw/bin/usb-stream-tune"
            "/run/current-system/sw/lib/systemd/systemd-sysupdate"
          ];
    }
  ];

  # usb-stream-tune on PATH (mkForce: the hil role forces the list too,
  # equal priority merges).
  environment.systemPackages = lib.mkForce [ usbStreamTune ];

  # USB SDR streaming on the ROC (rtl88xx work): real-time priority without
  # sudo (`chrt -f 80 taskset -c 3 prog` over ssh). Works because sshd uses PAM
  # (NixOS services.openssh.settings.UsePAM defaults to true).
  security.pam.loginLimits = [
    {
      domain = "nixos";
      type = "-";
      item = "rtprio";
      value = "90";
    }
    {
      domain = "nixos";
      type = "-";
      item = "nice";
      value = "-20";
    }
  ];

  # USB CDC-NCM link to the ESP32-S31 board, which mounts its root over NFS.
  roleConfig.hil.usbNetworks.s31 = {
    mac = "02:53:31:00:00:01";
    address = "10.31.0.1/24";
    nfsExports = [ "/srv/s31 10.31.0.2(rw,no_root_squash,no_subtree_check,insecure)" ];
  };
}
