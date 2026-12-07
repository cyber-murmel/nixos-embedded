# Role hardware-in-the-loop runner/proxy. Devices under test are plugged into it and reached remotely,
# see README.md
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.roleConfig.hil;
  enabled = builtins.elem "hil" config.roles;
  inherit (lib) mkOption mkEnableOption types;

  usbip = config.boot.kernelPackages.usbip;
  groups = [
    "dialout"
    "plugdev"
  ];
  # the user and the CI runners also run hil-usb bind/unbind
  usbipGroups = groups ++ [ "usbip" ];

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
      pkgs.coreutils
      pkgs.gnugrep
    ];
    text = ''
      # bind and unbind write to sysfs files that the group usbip may write (hil-usb-permissions)
      denied() {
        if [ "$(id -u)" != 0 ] && ! id -nG | tr ' ' '\n' | grep -qx usbip; then
          echo "hil-usb: user $(id -un) is not in the group usbip" >&2
        fi
      }
      case "''${1:-}" in
        list)
          usbip list -l
          ;;
        bind)
          [ -n "''${2:-}" ] || { echo "usage: hil-usb bind <busid>" >&2; exit 1; }
          # a bound device is exported by usbipd and is not usable on this board
          usbip bind -b "$2" || { denied; exit 1; }
          ;;
        unbind)
          [ -n "''${2:-}" ] || { echo "usage: hil-usb unbind <busid>" >&2; exit 1; }
          usbip unbind -b "$2" || { denied; exit 1; }
          ;;
        *)
          echo "usage: hil-usb list | bind <busid> | unbind <busid>" >&2
          echo "bound devices are exported by usbipd (localhost only, use ssh -L 3240:127.0.0.1:3240)" >&2
          exit 1
          ;;
      esac
    '';
  };

  # chgrp/chmod the usbip files of the given drivers under /sys/bus/usb/drivers
  usbipPermissions = pkgs.writeShellScript "hil-usb-permissions" ''
    d=/sys/bus/usb/drivers
    for drv in "$@"; do
      case $drv in
        usb) files="bind unbind" ;;
        usbip-host) files="bind unbind rebind" ;;
        *) continue ;;
      esac
      for f in $files; do
        ${pkgs.coreutils}/bin/chgrp usbip "$d/$drv/$f" && ${pkgs.coreutils}/bin/chmod 0220 "$d/$drv/$f" || true
      done
      if [ "$drv" = usbip-host ]; then
        ${pkgs.coreutils}/bin/chgrp usbip "$d/$drv/match_busid" && ${pkgs.coreutils}/bin/chmod 0664 "$d/$drv/match_busid" || true
      fi
    done
  '';

  autoBind = pkgs.writeShellScript "hil-usb-autobind" ''
    exec ${usbip}/bin/usbip bind -b "$1"
  '';

  nfsExports = lib.concatMap (n: n.nfsExports) (lib.attrValues cfg.usbNetworks);
  exportPath = e: if lib.isString e then lib.head (lib.splitString " " e) else e.path;
  formatExport = e: if lib.isString e then e else "${e.path} ${e.clients}(${e.options})";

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
    SupplementaryGroups = usbipGroups;
  };
in
{
  options.roleConfig.hil = {
    usbNetworks = mkOption {
      default = { };
      description = ''
        Networks over a USB Ethernet gadget (CDC-NCM) of a device under test. The host interface with the
        given MAC is renamed to the attribute name and gets the address whenever it appears, so it comes
        back after the device re-enumerates. Boot does not wait for it. If a network has nfsExports, the
        kernel NFS server runs (NFSv3 over TCP only) and the firewall trusts only these interfaces.
      '';
      type = types.attrsOf (
        types.submodule {
          options = {
            mac = mkOption {
              type = types.str;
              example = "02:53:31:00:00:01";
              description = "MAC address of the host side interface of the gadget link.";
            };
            address = mkOption {
              type = types.str;
              example = "10.31.0.1/24";
              description = "Address of this machine on the link, in CIDR notation.";
            };
            nfsExports = mkOption {
              default = [ ];
              example = [ "/srv/s31 10.31.0.2(rw,no_root_squash,no_subtree_check,insecure)" ];
              description = "Lines for /etc/exports, or attribute sets that are formatted into one.";
              type = types.listOf (
                types.either types.str (
                  types.submodule {
                    options = {
                      path = mkOption { type = types.str; };
                      clients = mkOption { type = types.str; };
                      options = mkOption {
                        type = types.str;
                        default = "rw,no_subtree_check";
                      };
                    };
                  }
                )
              );
            };
          };
        }
      );
    };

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
          default = [ "hil" ];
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
          default = [ "hil:host" ];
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
          # may write the sysfs files that usbip bind and unbind use, see hil-usb-permissions
          usbip = { };
        };
        users.users.nixos.extraGroups = usbipGroups;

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
              "0bda" # Realtek (RTL88xx Wi-Fi sticks for the rtl88xx SDR work)
              "0d28" # Arm DAPLink
              "10c4" # Silicon Labs CP210x
              "1366" # SEGGER J-Link
              "1a86" # WCH CH340
              "1915" # Nordic
              "1d50" # Black Magic Probe
              "1fc9" # NXP
              "2357" # TP-Link (Archer T4U v3, RTL8812BU)
              "2e8a" # Raspberry Pi (Picoprobe, RP2040)
              "303a" # Espressif
              "c251" # Keil
            ];
          in
          ''
            ACTION=="add", SUBSYSTEM=="drivers", KERNEL=="usb|usbip-host", RUN+="${usbipPermissions} %k"
          ''
          + lib.concatMapStrings (v: ''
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
              message = "hil: TCP port clash between usbipd (3240), serialPorts (port and port + 1) and gdbServers.";
            }
            {
              assertion = lib.all (p: p <= 65535) ports;
              message = "hil: a serialPorts port + 1 or another port is above 65535.";
            }
          ];

        boot.kernelModules = [ "usbip-host" ];

        # usbip bind/unbind without root: the group usbip may write these sysfs files (they
        # exist once usbip-host is loaded, the usb driver ones always). Two triggers:
        # this oneshot after the module load at boot (the usb driver registers before udev
        # runs), and a udev rule for each driver add event (module reload). Each file is
        # handled on its own, a missing one does not stop the others.
        systemd.services.hil-usb-permissions = {
          description = "Let the group usbip write the usbip sysfs files";
          wantedBy = [ "multi-user.target" ];
          after = [ "systemd-modules-load.service" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${usbipPermissions} usb usbip-host";
          };
        };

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

      (lib.mkIf (cfg.usbNetworks != { }) {
        # udev renames the interface by MAC, networkd configures it each time it appears.
        systemd.network.links = lib.mapAttrs' (
          name: n:
          lib.nameValuePair "40-usb-${name}" {
            matchConfig = {
              MACAddress = n.mac;
              Type = "ether";
            };
            linkConfig.Name = name;
          }
        ) cfg.usbNetworks;
        systemd.network.networks = lib.mapAttrs' (
          name: n:
          lib.nameValuePair "40-usb-${name}" {
            matchConfig.Name = name;
            address = [ n.address ];
            networkConfig.ConfigureWithoutCarrier = true;
            linkConfig.RequiredForOnline = "no";
          }
        ) cfg.usbNetworks;
      })

      (lib.mkIf (nfsExports != [ ]) {
        services.nfs.server = {
          enable = true;
          exports = lib.concatStringsSep "\n" (map formatExport nfsExports) + "\n";
        };
        services.nfs.settings.nfsd = {
          vers2 = false;
          vers3 = true;
          vers4 = false;
          udp = false;
          tcp = true;
        };
        systemd.tmpfiles.rules = map (e: "d ${exportPath e} 0755 root root -") nfsExports;
        # rpcbind (111), mountd and nfsd (2049) only on the USB links. They listen on all
        # addresses, so the firewall (off by default in minification.nix) has to be on.
        networking.firewall.enable = true;
        networking.firewall.trustedInterfaces = lib.attrNames (
          lib.filterAttrs (_: n: n.nfsExports != [ ]) cfg.usbNetworks
        );
      })

      (lib.mkIf cfg.ci.github.enable {
        services.github-runners.hil = {
          enable = true;
          inherit (cfg.ci.github) url tokenFile name extraLabels;
          extraPackages = hilPackages;
          # the default sandbox hides /dev and the supplementary groups
          serviceOverrides = runnerService // {
            PrivateDevices = false;
            PrivateUsers = false;
            # hil-usb bind writes to /sys
            ProtectKernelTunables = false;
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
