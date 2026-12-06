# Role zephyr-hil: the board is a Zephyr hardware-in-the-loop runner. Devices under test
# are plugged into it and reached remotely, see README.md.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.roleConfig.zephyr-hil;
  enabled = builtins.elem "zephyr-hil" config.roles;
  inherit (lib) mkOption mkEnableOption types;

  usbip = config.boot.kernelPackages.usbip;
  groups = [
    "dialout"
    "plugdev"
  ];

  python = pkgs.python3.withPackages (
    ps: with ps; [
      pyserial
      pyusb
      pyocd
      intelhex
      pyelftools
      west
      # twister
      pyyaml
      pykwalify
      psutil
      ply
      junitparser
      anytree
      tabulate
      colorama
      pytest
    ]
  );

  hilPackages = with pkgs; [
    openocd
    probe-rs-tools
    dfu-util
    stlink
    picotool
    esptool
    picocom
    tio
    usbutils
    uhubctl
    usbip
    ser2net
    gitMinimal
    bash
    python
    hil-usb
  ];

  # list/bind/unbind the devices that usbipd exports
  hil-usb = pkgs.writeShellApplication {
    name = "hil-usb";
    runtimeInputs = [
      usbip
      pkgs.usbutils
    ];
    text = ''
      sudo=
      if [ "$(id -u)" != 0 ]; then sudo=/run/wrappers/bin/sudo; fi
      case "''${1:-}" in
        list)
          # shellcheck disable=SC2086
          usbip list -l
          ;;
        bind)
          [ -n "''${2:-}" ] || { echo "usage: hil-usb bind <busid>" >&2; exit 1; }
          # a bound device is exported by usbipd and is not usable on this board
          # shellcheck disable=SC2086
          $sudo usbip bind -b "$2"
          ;;
        unbind)
          [ -n "''${2:-}" ] || { echo "usage: hil-usb unbind <busid>" >&2; exit 1; }
          # shellcheck disable=SC2086
          $sudo usbip unbind -b "$2"
          ;;
        *)
          echo "usage: hil-usb list | bind <busid> | unbind <busid>" >&2
          echo "bound devices are exported by usbipd (localhost only, use ssh -L 3240:127.0.0.1:3240)" >&2
          exit 1
          ;;
      esac
    '';
  };

  autoBind = pkgs.writeShellScript "hil-usb-autobind" ''
    exec ${usbip}/bin/usbip bind -b "$1"
  '';

  # Only this machine may talk to these services.
  localOnly = {
    IPAddressAllow = "localhost";
    IPAddressDeny = "any";
  };

  ser2netConfig = pkgs.writeText "ser2net.yaml" (
    "%YAML 1.1\n---\n"
    + lib.concatStrings (
      lib.mapAttrsToList (name: p: ''
        connection: &${name}-raw
          accepter: tcp,127.0.0.1,${toString p.port}
          enable: on
          connector: serialdev,${p.device},${toString p.baud}n81,local,nouucplock
        connection: &${name}-rfc2217
          accepter: telnet(rfc2217),tcp,127.0.0.1,${toString (p.port + 1)}
          enable: on
          connector: serialdev,${p.device},${toString p.baud}n81,local,nouucplock
      '') cfg.serialPorts
    )
  );

  gdbCommand =
    name: g:
    if g.tool == "openocd" then
      lib.escapeShellArgs (
        [
          "${pkgs.openocd}/bin/openocd"
          "-c"
          "bindto 127.0.0.1"
          "-c"
          "gdb_port ${toString g.port}"
          "-c"
          "tcl_port disabled"
          "-c"
          "telnet_port disabled"
        ]
        ++ g.args
      )
    else
      # pyocd listens on localhost unless --allow-remote is given
      lib.escapeShellArgs (
        [
          "${python}/bin/pyocd"
          "gdbserver"
          "--persist"
          "--port"
          (toString g.port)
        ]
        ++ g.args
      );

  # runner services need the serial and probe devices
  runnerService = {
    SupplementaryGroups = groups;
  };
in
{
  options.roleConfig.zephyr-hil = {
    usbip.autoBind = mkOption {
      type = types.listOf (types.strMatching "[0-9a-f]{4}:[0-9a-f]{4}");
      default = [ ];
      example = [ "0483:374b" ];
      description = "USB devices (vid:pid) that are bound to usbip as soon as they appear.";
    };

    serialPorts = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            device = mkOption {
              type = types.str;
              example = "/dev/serial/by-id/usb-STMicroelectronics_STM32_STLink_0669-if02";
              description = "Serial device.";
            };
            port = mkOption {
              type = types.port;
              description = "Raw TCP port on localhost. RFC2217 is served on the port after it.";
            };
            baud = mkOption {
              type = types.ints.positive;
              default = 115200;
              description = "Baud rate, the line is 8N1.";
            };
          };
        }
      );
      default = { };
      description = "Serial ports that ser2net offers on localhost (raw TCP and RFC2217).";
    };

    gdbServers = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            tool = mkOption {
              type = types.enum [
                "openocd"
                "pyocd"
              ];
              default = "openocd";
              description = "Program that serves GDB.";
            };
            args = mkOption {
              type = types.listOf types.str;
              default = [ ];
              example = [
                "-f"
                "interface/stlink.cfg"
                "-f"
                "target/stm32f4x.cfg"
              ];
              description = "Arguments that select the probe and the target.";
            };
            port = mkOption {
              type = types.port;
              default = 3333;
              description = "GDB port on localhost.";
            };
          };
        }
      );
      default = { };
      description = "GDB servers, one systemd service each, on localhost.";
    };

    ci = {
      github = {
        enable = mkEnableOption "a self-hosted GitHub Actions runner";
        url = mkOption {
          type = types.str;
          example = "https://github.com/owner/repo";
          description = "Repository or organization.";
        };
        tokenFile = mkOption {
          type = types.str;
          default = "/var/lib/hil-ci/github-token";
          description = "File with a PAT or registration token, put on the device after flashing.";
        };
        name = mkOption {
          type = types.str;
          default = config.networking.hostName;
          defaultText = lib.literalExpression "config.networking.hostName";
          description = "Runner name.";
        };
        extraLabels = mkOption {
          type = types.listOf types.str;
          default = [ "zephyr-hil" ];
          description = "Labels besides the default ones.";
        };
      };

      forgejo = {
        enable = mkEnableOption "a self-hosted Forgejo (Codeberg) Actions runner, host executor";
        url = mkOption {
          type = types.str;
          default = "https://codeberg.org";
          description = "Forgejo instance.";
        };
        tokenFile = mkOption {
          type = types.str;
          default = "/var/lib/hil-ci/forgejo-token";
          description = "Environment file with TOKEN=<registration token>, put on the device after flashing.";
        };
        name = mkOption {
          type = types.str;
          default = config.networking.hostName;
          defaultText = lib.literalExpression "config.networking.hostName";
          description = "Runner name.";
        };
        labels = mkOption {
          type = types.listOf types.str;
          default = [ "zephyr-hil:host" ];
          description = "Runner labels, host executor.";
        };
      };

      gitlab = {
        enable = mkEnableOption "a self-hosted GitLab runner, shell executor";
        tokenFile = mkOption {
          type = types.str;
          default = "/var/lib/hil-ci/gitlab-token";
          description = ''
            Environment file with CI_SERVER_URL=<url> and CI_SERVER_TOKEN=<runner authentication token>
            (glrt-...), put on the device after flashing.
          '';
        };
      };
    };
  };

  config = lib.mkIf enabled (
    lib.mkMerge [
      {
        # minification.nix forces this list, equal priority forced lists are merged.
        environment.systemPackages = lib.mkForce hilPackages;

        users.groups = {
          dialout = { };
          plugdev = { };
        };
        users.users.nixos.extraGroups = groups;

        services.udev.packages = with pkgs; [
          openocd
          picotool
          stlink
        ];
        # Debug probes and USB serial adapters that the packaged rules above do not cover.
        services.udev.extraRules =
          let
            vendors = [
              "0403" # FTDI
              "0483" # STMicroelectronics (ST-Link)
              "0d28" # Arm DAPLink
              "10c4" # Silicon Labs CP210x
              "1366" # SEGGER J-Link
              "1a86" # WCH CH340
              "1915" # Nordic
              "1d50" # Black Magic Probe
              "1fc9" # NXP
              "2e8a" # Raspberry Pi (Picoprobe, RP2040)
              "303a" # Espressif
              "c251" # Keil
            ];
          in
          lib.concatMapStrings (v: ''
            SUBSYSTEM=="usb", ATTR{idVendor}=="${v}", MODE="0660", GROUP="plugdev"
          '') vendors
          + lib.concatMapStrings (
            id:
            let
              parts = lib.splitString ":" id;
            in
            ''
              ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="${builtins.elemAt parts 0}", ATTR{idProduct}=="${builtins.elemAt parts 1}", RUN+="${autoBind} %k"
            ''
          ) cfg.usbip.autoBind;

        assertions =
          let
            ports =
              [ 3240 ]
              ++ lib.concatMap (p: [
                p.port
                (p.port + 1)
              ]) (lib.attrValues cfg.serialPorts)
              ++ map (g: g.port) (lib.attrValues cfg.gdbServers);
          in
          [
            {
              assertion = lib.length ports == lib.length (lib.unique ports);
              message = "zephyr-hil: TCP port clash between usbipd (3240), serialPorts (port and port + 1) and gdbServers.";
            }
            {
              assertion = lib.all (p: p <= 65535) ports;
              message = "zephyr-hil: a serialPorts port + 1 or another port is above 65535.";
            }
          ];

        boot.kernelModules = [ "usbip-host" ];

        systemd.services.usbipd = {
          description = "USB/IP daemon (localhost only, use ssh -L 3240:127.0.0.1:3240)";
          wantedBy = [ "multi-user.target" ];
          after = [ "systemd-modules-load.service" ];
          serviceConfig = {
            ExecStart = "${usbip}/bin/usbipd -4 --tcp-port 3240";
            Restart = "on-failure";
          }
          // localOnly;
        };
      }

      {
        # no systemd.services entry for ser2net without ports
        systemd.services.ser2net = lib.mkIf (cfg.serialPorts != { }) {
          description = "Serial ports on localhost";
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            ExecStart = "${pkgs.ser2net}/bin/ser2net -n -c ${ser2netConfig}";
            DynamicUser = true;
            SupplementaryGroups = groups;
            Restart = "on-failure";
            RestartSec = 5;
          }
          // localOnly;
        };
      }

      {
        systemd.services = lib.mapAttrs' (
          name: g:
          lib.nameValuePair "gdb-${name}" {
            description = "GDB server ${name} (${g.tool}) on localhost:${toString g.port}";
            wantedBy = [ "multi-user.target" ];
            serviceConfig = {
              ExecStart = gdbCommand name g;
              DynamicUser = true;
              SupplementaryGroups = groups;
              Restart = "on-failure";
              RestartSec = 10;
            }
            // localOnly;
          }
        ) cfg.gdbServers;
      }

      (lib.mkIf cfg.ci.github.enable {
        services.github-runners.hil = {
          enable = true;
          inherit (cfg.ci.github) url tokenFile name extraLabels;
          extraPackages = hilPackages;
          # the default sandbox hides /dev and the supplementary groups
          serviceOverrides = runnerService // {
            PrivateDevices = false;
            PrivateUsers = false;
            # the module sets ProtectClock (and with it a closed device cgroup)
            ProtectClock = false;
            DeviceAllow = [
              "char-usb_device rw"
              "char-ttyACM rw"
              "char-ttyUSB rw"
              "char-hidraw rw"
            ];
          };
        };
      })

      (lib.mkIf cfg.ci.github.enable {
        # The module's path has the full git (perl) and nix.
        systemd.services.github-runner-hil.path = lib.mkForce (
          (with pkgs; [
            bash
            coreutils
            findutils
            gnugrep
            gnused
            gnutar
            gzip
            systemd
          ])
          ++ hilPackages
        );
      })

      (lib.mkIf cfg.ci.forgejo.enable {
        services.gitea-actions-runner = {
          package = pkgs.forgejo-runner;
          instances.hil = {
            enable = true;
            inherit (cfg.ci.forgejo) url tokenFile name labels;
            hostPackages =
              with pkgs;
              [
                coreutils
                curl
                gawk
                gnused
                nodejs
              ]
              ++ hilPackages;
          };
        };
        systemd.services.gitea-runner-hil.serviceConfig = runnerService;
      })

      (lib.mkIf cfg.ci.gitlab.enable {
        # Not services.gitlab-runner: its module puts moreutils (perl) into the service.
        # The runner registers itself once with the token file, the config stays in /var/lib.
        systemd.services.gitlab-runner = {
          description = "GitLab Runner (shell executor)";
          wantedBy = [ "multi-user.target" ];
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          path = [
            pkgs.coreutils
          ]
          ++ hilPackages;
          environment.HOME = "/var/lib/gitlab-runner";
          serviceConfig = {
            DynamicUser = true;
            StateDirectory = "gitlab-runner";
            WorkingDirectory = "/var/lib/gitlab-runner";
            EnvironmentFile = cfg.ci.gitlab.tokenFile;
            ExecStartPre = pkgs.writeShellScript "gitlab-runner-register" ''
              conf=/var/lib/gitlab-runner/config.toml
              hash=$(printf '%s %s' "$CI_SERVER_URL" "$CI_SERVER_TOKEN" | ${pkgs.coreutils}/bin/sha256sum)
              # register again when the token file changed
              if [ -e "$conf" ] && [ "$(cat "$conf.hash" 2>/dev/null)" = "$hash" ]; then exit 0; fi
              rm -f "$conf"
              echo "$hash" > "$conf.hash"
              exec ${pkgs.gitlab-runner}/bin/gitlab-runner register --non-interactive \
                --config /var/lib/gitlab-runner/config.toml \
                --url "$CI_SERVER_URL" --token "$CI_SERVER_TOKEN" \
                --name ${lib.escapeShellArg config.networking.hostName} --executor shell
            '';
            ExecStart = "${pkgs.gitlab-runner}/bin/gitlab-runner run --config /var/lib/gitlab-runner/config.toml --working-directory /var/lib/gitlab-runner";
            Restart = "on-failure";
            RestartSec = 10;
          }
          // runnerService;
        };
      })
    ]
  );
}
