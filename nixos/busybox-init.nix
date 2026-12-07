# busybox as PID 1 instead of systemd, see busybox-init.md for the design.
#
# The NixOS module system stays as it is; this module replaces the pieces that
# start systemd: $toplevel/init (stage 2, busybox ash), /etc (symlinks from a
# manifest), users (userborn at build time), services (runit tools of
# busybox) and the shutdown. Everything is inert unless busyboxInit.enable.
{
  config,
  options,
  lib,
  pkgs,
  ...
}:

let
  inherit (lib)
    mkOption
    mkIf
    mkMerge
    mkDefault
    mkForce
    types
    ;

  cfg = config.busyboxInit;
  bb = cfg.package;

  sanitize = lib.strings.sanitizeDerivationName;

  # A shell script from nixos/busybox-init/, substituted and syntax checked
  # with the build platform's busybox ash.
  mkScript =
    name: src: replacements:
    let
      substituted = pkgs.replaceVars src replacements;
    in
    pkgs.runCommandLocal name { nativeBuildInputs = [ pkgs.buildPackages.busybox ]; } ''
      ash -n ${substituted}
      install -m755 ${substituted} $out
    '';

  # ---- console -------------------------------------------------------------

  consoleParams = lib.filter (lib.hasPrefix "console=") config.boot.kernelParams;
  lastConsole = if consoleParams == [ ] then null else lib.removePrefix "console=" (lib.last consoleParams);
  consoleParts = if lastConsole == null then [ ] else lib.splitString "," lastConsole;
  consoleDevice = if consoleParts == [ ] then null else lib.head consoleParts;
  consoleBaud =
    let
      m = if lib.length consoleParts > 1 then builtins.match "([0-9]+).*" (lib.elemAt consoleParts 1) else null;
    in
    if m == null then 115200 else lib.toInt (lib.head m);

  gettys =
    lib.optional (cfg.console.device != null && cfg.console.login != "none") {
      tty = cfg.console.device;
      baud = cfg.console.baud;
      term = "vt100";
      login = cfg.console.login == "login";
    }
    ++ cfg.gettys;

  # ---- services ------------------------------------------------------------

  enabledServices = lib.filterAttrs (_: s: s.enable) cfg.services;
  oneshots = lib.filterAttrs (_: s: s.type == "oneshot") enabledServices;
  respawns = lib.filterAttrs (_: s: s.type == "respawn") enabledServices;

  # a before b when a is in b.after
  sortedOneshots = lib.toposort (a: b: lib.elem a oneshots.${b}.after) (lib.attrNames oneshots);
  oneshotOrder = sortedOneshots.result or [ ];
  oneshotsOfStage = stage: lib.filter (n: oneshots.${n}.stage == stage) oneshotOrder;

  envLines =
    svc:
    [ "export PATH=${lib.makeBinPath (svc.path ++ [ bb ])}" ]
    ++ lib.mapAttrsToList (k: v: "export ${k}=${lib.escapeShellArg v}") svc.environment;

  mainScript =
    name: svc:
    pkgs.writeScript "busybox-init-${sanitize name}" (
      lib.concatLines (
        [ "#!${bb}/bin/sh" ] ++ envLines svc ++ [ svc.script ]
      )
    );

  # What the supervisor or the oneshot runner executes: the main script, as
  # another user when asked for.
  userPrefix =
    svc:
    if svc.user == null then
      ""
    else
      "${bb}/bin/chpst -u ${lib.escapeShellArg (svc.user + lib.optionalString (svc.group != null) ":${svc.group}")} ";

  oneshotRunner =
    name: svc:
    if svc.user == null then
      mainScript name svc
    else
      pkgs.writeScript "busybox-init-${sanitize name}-run" ''
        #!${bb}/bin/sh
        exec ${userPrefix svc}${mainScript name svc}
      '';

  oneshotStop =
    name: svc:
    pkgs.writeScript "busybox-init-${sanitize name}-stop" ''
      #!${bb}/bin/sh
      ${lib.concatLines (envLines svc)}
      ${svc.stop}
    '';

  waitFor =
    svc:
    lib.concatMapStringsSep "\n" (dep: ''
      w=0
      while [ ! -e /run/init/ran/${dep} ] && [ $w -lt 120 ]; do sleep 1; w=$((w + 1)); done
      if [ ! -e /run/init/done/${dep} ]; then
        echo "dependency ${dep} did not complete" >&2
        exit 1
      fi
    '') svc.after;

  respawnEntries = lib.concatLists (
    lib.mapAttrsToList (
      name: svc:
      let
        dir = "services/${name}";
        run = pkgs.writeScript "busybox-init-${sanitize name}-run" (
          lib.concatLines (
            [ "#!${bb}/bin/sh" ]
            ++ envLines svc
            ++ lib.optional (svc.log == "syslog") "exec 2>&1"
            ++ lib.optional (svc.log == "none") "exec >/dev/null 2>&1"
            ++ [
              (waitFor svc)
              svc.preStart
              "exec ${userPrefix svc}${mainScript name svc}"
            ]
          )
        );
        finish = pkgs.writeScript "busybox-init-${sanitize name}-finish" ''
          #!${bb}/bin/sh
          ${lib.concatLines (envLines svc)}
          ${svc.stop}
          sleep ${toString svc.restartDelay}
        '';
        logRun = pkgs.writeScript "busybox-init-${sanitize name}-log" ''
          #!${bb}/bin/sh
          exec ${bb}/bin/logger -t ${lib.escapeShellArg name} -p daemon.info
        '';
      in
      [
        {
          name = "${dir}/run";
          path = run;
        }
        {
          name = "${dir}/finish";
          path = finish;
        }
        {
          name = "${dir}/supervise";
          path = "/run/supervise/${name}";
        }
      ]
      ++ lib.optionals (svc.log == "syslog") [
        {
          name = "${dir}/log/run";
          path = logRun;
        }
        {
          name = "${dir}/log/supervise";
          path = "/run/supervise/${name}.log";
        }
      ]
    ) respawns
  );

  oneshotList =
    stage:
    lib.concatMapStrings (
      n:
      let
        svc = oneshots.${n};
      in
      "${n} ${oneshotRunner n svc} ${if svc.after == [ ] then "-" else lib.concatStringsSep "," svc.after}\n"
    ) (oneshotsOfStage stage);

  oneshotStops = lib.concatMapStrings (
    n:
    let
      svc = oneshots.${n};
    in
    lib.optionalString (svc.stop != "") "${n} ${oneshotStop n svc}\n"
  ) (lib.reverseList oneshotOrder);

  # ---- /etc ----------------------------------------------------------------

  excluded = target: lib.any (e: target == e || lib.hasPrefix "${e}/" target) cfg.etc.exclude;
  etcEntries = lib.filter (e: e.enable && !excluded e.target) (lib.attrValues config.environment.etc);

  # Same layout as the upstream system.build.etc ($out/etc/<target> plus
  # .mode, .uid, .gid files), so that uki.nix and tmpfiles.nix keep working.
  etcDrv =
    pkgs.runCommandLocal "etc"
      {
        passthru.targets = map (e: e.target) etcEntries;
      }
      ''
        set -euo pipefail

        makeEtcEntry() {
          src="$1"
          target="$2"
          mode="$3"
          user="$4"
          group="$5"

          if [[ "$src" = *'*'* ]]; then
            mkdir -p "$out/etc/$target"
            for fn in $src; do
              ln -s "$fn" "$out/etc/$target/"
            done
          else
            mkdir -p "$out/etc/$(dirname "$target")"
            if ! [ -e "$out/etc/$target" ]; then
              ln -s "$src" "$out/etc/$target"
            else
              echo "duplicate entry $target -> $src"
              if [ "$(readlink "$out/etc/$target")" != "$src" ]; then
                echo "mismatched duplicate entry $(readlink "$out/etc/$target") <-> $src"
                exit 1
              fi
            fi

            if [ "$mode" != symlink ]; then
              echo "$mode" > "$out/etc/$target.mode"
              echo "$user" > "$out/etc/$target.uid"
              echo "$group" > "$out/etc/$target.gid"
            fi
          fi
        }

        mkdir -p "$out/etc"
        ${lib.concatMapStringsSep "\n" (
          e:
          lib.escapeShellArgs [
            "makeEtcEntry"
            "${e.source}"
            e.target
            e.mode
            e.user
            e.group
          ]
        ) etcEntries}
      '';

  etcManifest = lib.concatMapStrings (
    e:
    if e.mode == "symlink" then
      "link ${e.target}\n"
    else if e.mode == "direct-symlink" then
      "direct ${e.target} ${e.source}\n"
    else
      "copy ${e.target} ${e.mode} ${e.user} ${e.group}\n"
  ) etcEntries;

  validEtcMode = e: e.mode == "symlink" || e.mode == "direct-symlink" || builtins.match "[0-7]{3,4}" e.mode != null;

  # ---- mounts, swap, dirs, sysctl -------------------------------------------

  mountLine =
    fs:
    let
      isFlag = o: o == "nofail" || o == "noauto";
      flags =
        lib.filter isFlag fs.options
        ++ lib.optional (fs.mountPoint == config.boot.loader.efi.efiSysMountPoint) (
          if cfg.update.enable then "nofail" else "noauto"
        )
        ++ lib.optional fs.neededForBoot "boot";
      opts = lib.filter (
        o: !(isFlag o) && !(lib.hasPrefix "x-" (lib.toLower o)) && o != "_netdev"
      ) fs.options;
      orDash = l: if l == [ ] then "-" else lib.concatStringsSep "," l;
    in
    "${if fs.device == null then fs.fsType else fs.device} ${fs.mountPoint} ${fs.fsType} ${orDash opts} ${orDash (lib.unique flags)}\n";

  mounts = lib.concatMapStrings mountLine config.system.build.fileSystems;

  swapLines = lib.concatMapStrings (
    s: "${if s.priority == null then "-" else toString s.priority} ${s.device}\n"
  ) config.swapDevices;

  dirLines = lib.concatStrings (
    lib.mapAttrsToList (path: d: "${path} ${d.mode} ${d.user} ${d.group}\n") cfg.dirs
  );

  sysctlValue = v: if v == true then "1" else if v == false then "0" else toString v;
  sysctlLines = lib.concatStrings (
    lib.mapAttrsToList (k: v: "${k} = ${sysctlValue v}\n") (
      lib.filterAttrs (_: v: v != null) config.boot.kernel.sysctl
    )
  );

  modulesLines = lib.concatMapStrings (m: "${m}\n") config.boot.kernelModules;

  # ---- the generated tree ----------------------------------------------------

  textFile = name: text: pkgs.writeText "busybox-init-${name}" text;

  mdevSh = mkScript "busybox-init-mdev.sh" ./busybox-init/mdev.sh { busybox = bb; };
  runOneshots = mkScript "busybox-init-run-oneshots" ./busybox-init/run-oneshots.sh { busybox = bb; };
  stopScript = mkScript "busybox-init-stop" ./busybox-init/stop.sh { busybox = bb; };

  initDir = pkgs.linkFarm "busybox-init" (
    [
      {
        name = "mounts";
        path = textFile "mounts" mounts;
      }
      {
        name = "swap";
        path = textFile "swap" swapLines;
      }
      {
        name = "dirs";
        path = textFile "dirs" dirLines;
      }
      {
        name = "sysctl";
        path = textFile "sysctl" sysctlLines;
      }
      {
        name = "modules";
        path = textFile "modules" modulesLines;
      }
      {
        name = "etc.manifest";
        path = textFile "etc.manifest" etcManifest;
      }
      {
        name = "early.sh";
        path = textFile "early.sh" cfg.earlyCommands;
      }
      {
        name = "post.sh";
        path = textFile "post.sh" config.boot.postBootCommands;
      }
      {
        name = "oneshots.early";
        path = textFile "oneshots.early" (oneshotList "early");
      }
      {
        name = "oneshots.late";
        path = textFile "oneshots.late" (oneshotList "late");
      }
      {
        name = "oneshot-stops";
        path = textFile "oneshot-stops" oneshotStops;
      }
      {
        name = "run-oneshots";
        path = runOneshots;
      }
      {
        name = "stop";
        path = stopScript;
      }
      {
        name = "mdev.sh";
        path = mdevSh;
      }
    ]
    ++ respawnEntries
  );

  stage2 = mkScript "busybox-init-stage2" ./busybox-init/init.sh {
    busybox = bb;
    systemConfig = null; # substituted by top-level.nix
    hostname = cfg.hostname;
    hotplug = if cfg.devices.hotplug then "1" else "0";
    diskLinks = if cfg.devices.diskLinks then "1" else "0";
    emergencyShell = if cfg.emergencyShell then "1" else "0";
    etcTmpfs = if cfg.etc.tmpfs then "1" else "0";
    mountTimeout = toString cfg.mountTimeout;
    tmpSize = if cfg.tmp.size == null then "" else cfg.tmp.size;
    runMaxKiB = toString cfg.run.maxSizeKiB;
    mdevSh = "${mdevSh}";
    espMount = config.boot.loader.efi.efiSysMountPoint;
    nixStoreMountOpts = lib.concatStringsSep " " config.boot.nixStoreMountOpts;
  };

  # ---- the systemd stub --------------------------------------------------------

  # Modules read passthru attributes of systemd.package (interfaceVersion,
  # withTpm2Units, kbd, ...), so the stub carries the real passthru. Passthru
  # values are lazy and only cost something when interpolated into a build.
  systemdStub = pkgs.runCommand "busyboxinit-no-systemd" { passthru = pkgs.systemd.passthru; } ''
    mkdir -p $out
  '';

  scriptedInitrd = config.boot.initrd.enable && !config.boot.initrd.systemd.enable;

  # ---- updater (bb-update) ---------------------------------------------------

  upd = cfg.update;
  hasAb = options ? abImage;
  updId = config.system.image.id;

  # only the binary: pkgs.zstd.bin also has shell scripts (zstdgrep) that pull in bash and grep
  zstdOnly = pkgs.runCommand "zstd-only-${pkgs.zstd.version}" { meta.mainProgram = "zstd"; } ''
    mkdir -p $out/bin
    cp ${pkgs.zstd.bin}/bin/zstd $out/bin/zstd
  '';

  # only the sfdisk binary of util-linux; its libraries (fdisk, smartcols, uuid, blkid) come
  # with it as references, bash and the other tools do not
  sfdiskOnly = pkgs.runCommand "sfdisk-only-${pkgs.util-linuxMinimal.version}" { } ''
    mkdir -p $out/bin
    cp ${pkgs.util-linuxMinimal.bin}/bin/sfdisk $out/bin/sfdisk
  '';

  updPath = lib.makeBinPath [
    upd.decompressor
    upd.sfdisk
  ];

  bbUpdateLib = mkScript "bb-update-lib.sh" ./busybox-init/update-lib.sh { };

  # An ext4 image of a system for a slot: the closure of the toplevel in /nix/store, /sbin/init
  # pointing to its init (the kernel command line of the S31 is fixed and has no init=, so every
  # slot needs a stable entry point), the directories the system expects, and extraMiB of free
  # space (the file system is sized to its contents by make-ext4-fs).
  mkSlotImage =
    {
      toplevel,
      extraMiB ? 64,
      sizeMiB ? null, # exact size of the file system, with at least minFreeMiB free; else toplevel + extraMiB
      minFreeMiB ? 32,
      volumeLabel ? "root",
    }:
    let
      bp = pkgs.buildPackages;
      base = bp.callPackage "${pkgs.path}/nixos/lib/make-ext4-fs.nix" {
        pkgs = bp;
        storePaths = [ toplevel ];
        inherit volumeLabel;
        populateImageCommands = ''
          mkdir -p files/etc files/tmp files/var files/sbin
          ln -s ${toplevel}/init files/sbin/init
        '';
      };
    in
    bp.runCommand "slot-image-${toplevel.name}" { nativeBuildInputs = [ bp.e2fsprogs ]; } ''
      cp ${base} $out
      chmod u+w $out
      ${
        if sizeMiB == null then
          "truncate -s +${toString extraMiB}M $out"
        else
          ''
            used=$(stat -c %s $out)
            if [ $(( used + ${toString minFreeMiB} * 1048576 )) -gt $(( ${toString sizeMiB} * 1048576 )) ]; then
              echo "the system needs $(( used / 1048576 )) MiB, a slot of ${toString sizeMiB} MiB has less than ${toString minFreeMiB} MiB free" >&2
              exit 1
            fi
            truncate -s ${toString sizeMiB}M $out
          ''
      }
      rc=0
      e2fsck -fp $out || rc=$?
      if [ $rc -gt 1 ]; then echo "e2fsck exit status $rc"; exit 1; fi
      resize2fs $out > /dev/null
    '';

  bbUpdateScript = mkScript "bb-update" ./busybox-init/update.sh {
    busybox = bb;
    path = updPath;
    url = lib.escapeShellArg (lib.removeSuffix "/" (toString upd.url));
    image = lib.escapeShellArg upd.image;
    backend = upd.backend;
    verify = if upd.verify then "1" else "0";
    reboot = if upd.reboot then "1" else "0";
    currentFrom = lib.escapeShellArg upd.currentFrom;
    slots = lib.concatStringsSep " " upd.slots;
    ukiEnable = if upd.uki.enable then "1" else "0";
    ukiPattern = lib.escapeShellArg upd.uki.pattern;
    espMount = lib.escapeShellArg upd.uki.espMount;
    decompressor = lib.escapeShellArg (lib.getExe upd.decompressor);
    lib = bbUpdateLib;
    activate = pkgs.writeText "bb-update-activate" upd.activate;
    write = pkgs.writeText "bb-update-write" upd.write;
  };

  bbUpdate = pkgs.runCommandLocal "bb-update" { } ''
    mkdir -p $out/bin
    cp ${bbUpdateScript} $out/bin/bb-update
  '';

  # The same layout as system.build.sysupdate-package of machines/common/ab-image.nix:
  # <image file>.<ext> and <uki>.efi files plus SHA256SUMS (written by `sha256sum *`).
  mkUpdatePackage =
    {
      image,
      version,
      ukis ? [ ],
      compression ? "zstd",
    }:
    let
      bp = pkgs.buildPackages;
      ext =
        {
          zstd = "zst";
          xz = "xz";
          gzip = "gz";
        }
        .${compression};
      compress =
        {
          zstd = "zstd -q -T$NIX_BUILD_CORES -3 --rm";
          xz = "xz -T$NIX_BUILD_CORES --rm";
          gzip = "gzip -9";
        }
        .${compression};
      imageName = lib.replaceStrings [ "@v" ] [ version ] upd.image;
      ukiName = lib.replaceStrings [ "@v" ] [ version ] upd.uki.pattern;
      ukiEntries = map (u: if lib.isAttrs u then u else { file = u; name = ukiName; }) ukis;
    in
    bp.runCommand "update-package-${version}" { nativeBuildInputs = [ bp.zstd bp.xz bp.gzip ]; } ''
      mkdir $out
      cp ${image} $out/${imageName}
      ${lib.concatMapStringsSep "\n" (u: "cp ${u.file} $out/${u.name}") ukiEntries}
      cd $out
      chmod u+w *
      ${compress} ${imageName}
      sha256sum * > SHA256SUMS
    '';

  # udhcpc script: address, default route and /run/resolv.conf (busybox ash, busybox ip)
  udhcpcScript = pkgs.writeScript "udhcpc-script" ''
    #!${bb}/bin/sh
    export PATH=${bb}/bin
    case $1 in
      deconfig)
        ip -4 addr flush dev "$interface"
        ip link set "$interface" up
        ;;
      bound | renew)
        # keep the address (and open connections) when a renew hands out the same one
        if ! ip -4 addr show dev "$interface" | grep -q "inet $ip/$mask "; then
          ip -4 addr flush dev "$interface"
          ip addr add "$ip/$mask" ''${broadcast:+broadcast $broadcast} dev "$interface"
        fi
        # only the default routes: the subnet route of the address must stay
        while ip -4 route del default dev "$interface" 2> /dev/null; do :; done
        for r in $router; do
          ip route add default via "$r" dev "$interface" && break
        done
        {
          [ -n "$domain" ] && echo "search $domain"
          for d in $dns; do echo "nameserver $d"; done
        } > /run/resolv.conf.$$
        mv /run/resolv.conf.$$ /run/resolv.conf
        ;;
    esac
    exit 0
  '';

  serviceModule =
    { name, ... }:
    {
      options = {
        enable = mkOption {
          type = types.bool;
          default = true;
          description = "Whether this service is part of the system.";
        };
        type = mkOption {
          type = types.enum [
            "respawn"
            "oneshot"
          ];
          default = "respawn";
          description = ''
            respawn: a daemon in the foreground, supervised by runsv (the script must exec
            it). oneshot: run once at boot, in dependency order, to completion.
          '';
        };
        script = mkOption {
          type = types.lines;
          description = "The service. busybox ash syntax, no bashisms.";
        };
        path = mkOption {
          type = types.listOf types.package;
          default = [ ];
          description = "Packages whose bin directories are put in PATH of the script, before busybox.";
        };
        environment = mkOption {
          type = types.attrsOf types.str;
          default = { };
          description = "Environment variables of the script.";
        };
        user = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "Run as this user (chpst -u). Null: root.";
        };
        group = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "Group, only with user.";
        };
        after = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = ''
            Names of oneshot services that must have completed before this one. A oneshot is
            skipped when one of them failed; a respawn service waits for them and exits
            (and is restarted) when one failed.
          '';
        };
        stage = mkOption {
          type = types.enum [
            "early"
            "late"
          ];
          default = "early";
          description = ''
            Oneshot only. early: before the daemons start (inittab ::sysinit). late: after
            runsvdir started (::once), for things that need the network or a daemon.
          '';
        };
        preStart = mkOption {
          type = types.lines;
          default = "";
          description = "Respawn: commands run by the run script before the script is executed.";
        };
        stop = mkOption {
          type = types.lines;
          default = "";
          description = ''
            Oneshot: run at shutdown in reverse order, before processes are killed.
            Respawn: run by the finish script of runsv after each exit.
          '';
        };
        log = mkOption {
          type = types.enum [
            "syslog"
            "console"
            "none"
          ];
          default = "syslog";
          description = ''
            Respawn: where output goes. syslog: through logger -t <name> (a runit log service);
            console: left on the console; none: discarded.
          '';
        };
        restartDelay = mkOption {
          type = types.ints.unsigned;
          default = 1;
          description = "Respawn: seconds to wait before the supervisor restarts the daemon.";
        };
        description = mkOption {
          type = types.str;
          default = "";
          description = "Free text, used in warnings.";
        };
      };
    };

  dirModule = {
    options = {
      mode = mkOption {
        type = types.str;
        default = "0755";
      };
      user = mkOption {
        type = types.str;
        default = "root";
      };
      group = mkOption {
        type = types.str;
        default = "root";
      };
    };
  };
in
{
  options.busyboxInit = {
    enable = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Use busybox as init system (PID 1, runit style supervision, mdev) instead of systemd.
        All systemd based NixOS services are inert then; see nixos/busybox-init.md.
      '';
    };

    package = mkOption {
      type = types.package;
      default = pkgs.busybox;
      defaultText = lib.literalExpression "pkgs.busybox";
      description = ''
        busybox with init, runsvdir, runsv, sv, chpst, syslogd, klogd, logread, logger, mdev,
        getty, login, mount, umount, swapon, swapoff, modprobe, sysctl, blkid and mountpoint.
      '';
    };

    stubSystemd = mkOption {
      type = types.bool;
      default = !config.boot.initrd.enable;
      defaultText = lib.literalExpression "!config.boot.initrd.enable";
      description = ''
        Replace systemd.package by an empty stub that keeps the passthru attributes, so that
        systemd (which does not build on musl) is not part of the closure. A scripted initrd
        takes udev from systemd.package, so the stub is an error together with it unless
        initrdUsesUdev is false.
      '';
    };

    initrdUsesUdev = mkOption {
      type = types.bool;
      default = scriptedInitrd;
      defaultText = lib.literalExpression "config.boot.initrd.enable && !config.boot.initrd.systemd.enable";
      description = ''
        Whether the initrd needs the real systemd package (udev from the nixpkgs scripted
        stage 1). Setting this to false is only valid with a stage 1 that is not the nixpkgs
        one (a board that ships its own mdev based initrd): nixpkgs stage-1.nix copies udev from
        systemd.package unconditionally, so a stub there breaks the initrd build.
      '';
    };

    hostname = mkOption {
      type = types.str;
      default = config.networking.hostName;
      defaultText = lib.literalExpression "config.networking.hostName";
      description = "Host name written to /proc/sys/kernel/hostname at boot.";
    };

    console = {
      device = mkOption {
        type = types.nullOr types.str;
        default = consoleDevice;
        defaultText = lib.literalExpression "last console= of boot.kernelParams";
        description = "Console tty (without /dev/) that gets a getty or a shell. Null: none.";
      };
      baud = mkOption {
        type = types.int;
        default = consoleBaud;
        defaultText = lib.literalExpression "baud rate of the last console= of boot.kernelParams, else 115200";
        description = "Baud rate of the console getty.";
      };
      login = mkOption {
        type = types.enum [
          "login"
          "shell"
          "none"
        ];
        default = "login";
        description = "login: getty and login; shell: a shell without authentication (bring-up); none.";
      };
    };

    dhcp = {
      interfaces = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "eth0" ];
        description = ''
          Network interfaces that get an address from DHCP: one respawn service `udhcpc-<name>`
          each (busybox udhcpc, it waits until the interface exists, e.g. a USB adapter). The
          default script sets the address, the default route and /run/resolv.conf
          (/etc/resolv.conf links there).
        '';
      };
    };

    gettys = mkOption {
      type = types.listOf (
        types.submodule {
          options = {
            tty = mkOption { type = types.str; };
            baud = mkOption {
              type = types.int;
              default = 115200;
            };
            term = mkOption {
              type = types.str;
              default = "vt100";
            };
            login = mkOption {
              type = types.bool;
              default = true;
            };
          };
        }
      );
      default = [ ];
      description = "More ttys with a getty, in addition to the console.";
    };

    syslog = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "syslogd with a shared memory ring buffer (read with logread).";
      };
      bufferKiB = mkOption {
        type = types.int;
        default = 64;
        description = "Size of the ring buffer.";
      };
      klogd = mkOption {
        type = types.bool;
        default = true;
        description = "Copy kernel messages into the ring.";
      };
      file = mkOption {
        type = types.nullOr types.path;
        default = null;
        description = "Optional persistent log file (flash wear).";
      };
      remote = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "host:port to forward messages to (syslogd -R).";
      };
    };

    devices = {
      hotplug = mkOption {
        type = types.bool;
        default = true;
        description = "Run mdev -s at boot and register mdev as kernel hotplug helper.";
      };
      diskLinks = mkOption {
        type = types.bool;
        default = true;
        description = "Create /dev/disk/by-partlabel, by-label and by-uuid, at boot and from mdev.";
      };
    };

    mdevRules = mkOption {
      type = types.lines;
      default = "";
      description = "Lines appended to /etc/mdev.conf.";
    };

    mountTimeout = mkOption {
      type = types.ints.unsigned;
      default = 10;
      description = "Seconds to wait for a /dev/... device of a file system or swap (USB storage).";
    };

    dirs = mkOption {
      type = types.attrsOf (types.submodule dirModule);
      default = { };
      description = "Directories created (and chmod/chowned) at every boot, after /etc.";
    };

    tmp.size = mkOption {
      type = types.nullOr types.str;
      default = "1M";
      description = "Size of the tmpfs on /tmp (when it is not a mount point). Null: no tmpfs.";
    };

    run.maxSizeKiB = mkOption {
      type = types.int;
      default = 4096;
      description = "/run is a tmpfs of 25% of the RAM, at most this size.";
    };

    etc = {
      exclude = mkOption {
        type = types.listOf types.str;
        default = [
          "systemd"
          "pam.d"
          "udev"
          "dbus-1"
          "security"
          # only read by systemd components, and they drag packages in
          "tmpfiles.d"
          "sysctl.d"
          "environment.d"
          "binfmt.d"
          "modules-load.d"
          "kbd"
          "sudoers"
          "default"
          "login.defs"
          "lvm"
          "nix"
        ];
        description = "environment.etc targets (and everything below them) that are not used.";
      };
      tmpfs = mkOption {
        type = types.bool;
        default = false;
        description = "Mount a tmpfs on /etc and rebuild it at every boot (read-only roots).";
      };
    };

    earlyCommands = mkOption {
      type = types.lines;
      default = "";
      description = "ash commands run after the mounts and before /etc is set up.";
    };

    emergencyShell = mkOption {
      type = types.bool;
      default = true;
      description = "A failed essential mount drops to a shell on the console.";
    };

    allowDynamicIds = mkOption {
      type = types.bool;
      default = false;
      description = "Do not require an explicit uid for every user and gid for every group.";
    };

    zram = {
      enable = mkOption {
        type = types.bool;
        default = config.zramSwap.enable;
        defaultText = lib.literalExpression "config.zramSwap.enable";
        description = "zram swap, set up by an early oneshot.";
      };
      algorithm = mkOption {
        type = types.str;
        default = config.zramSwap.algorithm;
        defaultText = lib.literalExpression "config.zramSwap.algorithm";
      };
      memoryPercent = mkOption {
        type = types.int;
        default = config.zramSwap.memoryPercent;
        defaultText = lib.literalExpression "config.zramSwap.memoryPercent";
      };
      priority = mkOption {
        type = types.int;
        default = config.zramSwap.priority;
        defaultText = lib.literalExpression "config.zramSwap.priority";
      };
    };

    update = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Install bb-update, the A/B updater (nixos/busybox-init.md section 5), and mount the
          ESP at boot (it holds the UKIs). It pulls sfdisk (util-linux) and the decompressor
          into the closure.
        '';
      };
      url = mkOption {
        type = types.nullOr types.str;
        default = if hasAb then config.abImage.updateUrl else null;
        defaultText = lib.literalExpression "config.abImage.updateUrl (when machines/common/ab-image.nix is imported), else null";
        description = "Base URL that serves the files of the update package (with SHA256SUMS).";
      };
      auto = mkOption {
        type = types.bool;
        default = if hasAb then config.abImage.autoUpdate else false;
        defaultText = lib.literalExpression "config.abImage.autoUpdate when it exists, else false";
        description = "Run `bb-update install` every `interval` seconds (respawn service `bb-update`).";
      };
      interval = mkOption {
        type = types.ints.positive;
        default = 21600;
        description = "Seconds between two automatic checks.";
      };
      reboot = mkOption {
        type = types.bool;
        default = false;
        description = "Reboot after a successful install (bb-update install, automatic or manual).";
      };
      slots = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [
          "/dev/disk/by-partuuid/aaaa"
          "/dev/disk/by-partuuid/bbbb"
        ];
        description = ''
          Device nodes of the slots. Use names that do not change when the activate hook swaps
          partition labels (by-partuuid, or a fixed node), not by-partlabel. bb-update refuses
          with fewer than two existing slots.
        '';
      };
      currentFrom = mkOption {
        type = types.str;
        default = "/";
        description = "Mount point whose device identifies the running slot (\"/nix/store\" on the Luckfox).";
      };
      image = mkOption {
        type = types.str;
        default = if updId != null then "${updId}_@v.nix-store.raw" else "system_@v.slot.raw";
        defaultText = lib.literalExpression ''"''${config.system.image.id}_@v.nix-store.raw"'';
        description = ''
          File name of the image in the package, @v is the version. The package carries it
          compressed (suffix .zst, .xz or .gz).
        '';
      };
      backend = mkOption {
        type = types.enum [
          "image"
          "custom"
        ];
        default = "image";
        description = "image: dd of the decompressed stream to the slot. custom: `write` does it.";
      };
      uki = {
        enable = mkOption {
          type = types.bool;
          default = false;
          description = "Also install the UKI of the new version to espMount/EFI/Linux and keep the newest two.";
        };
        espMount = mkOption {
          type = types.str;
          default = "/boot";
          description = "Where the ESP is mounted.";
        };
        pattern = mkOption {
          type = types.str;
          default = "${config.boot.uki.name}_@v.efi";
          defaultText = lib.literalExpression ''"''${config.boot.uki.name}_@v.efi"'';
          description = "File name of the UKI in the package, @v is the version.";
        };
      };
      activate = mkOption {
        type = types.lines;
        default = "";
        example = "swap_labels \"$OLD_DEV\" \"$SLOT_DEV\"";
        description = ''
          Shell (busybox ash, run with `set -e`) after the image is written and verified. Pure
          hook: nothing in this module touches a boot loader. Environment: SLOT_DEV (the new
          slot), NEW_VERSION, OLD_DEV, OLD_VERSION. Functions: `relabel <dev> <label>` and
          `swap_labels <devA> <devB>`: they change GPT partition names of partitions of one
          disk with ONE write of the table (sfdisk, kernel not told). Default: nothing.
        '';
      };
      write = mkOption {
        type = types.lines;
        default = "";
        description = "backend custom: shell that reads the decompressed image on stdin and writes it to $SLOT_DEV.";
      };
      verify = mkOption {
        type = types.bool;
        default = true;
        description = "Check the SHA256SUMS hash of the downloaded file (nothing is signed yet, as in ab-image.nix).";
      };
      sfdisk = mkOption {
        type = types.package;
        default = sfdiskOnly;
        defaultText = lib.literalExpression "the sfdisk binary of util-linux-minimal alone";
        description = "Provides bin/sfdisk for the label helpers of the activate hook.";
      };
      mkSlotImage = mkOption {
        type = types.raw;
        readOnly = true;
        default = mkSlotImage;
        defaultText = lib.literalExpression "function";
        description = ''
          `{ toplevel, extraMiB ? 64, sizeMiB ? null, minFreeMiB ? 32, volumeLabel ? "root" }`: the
          ext4 image of a slot with the closure of `toplevel`, `/sbin/init` pointing to
          `toplevel/init` (a fixed kernel command line has no init=) and `extraMiB` of free
          space. With `sizeMiB` the image has exactly that size (a slot of a fixed size, so that
          a later and bigger system still fits) and the build fails when less than `minFreeMiB`
          would be free. Put it into a package with mkPackage.
        '';
      };
      decompressor = mkOption {
        type = types.package;
        default = zstdOnly;
        defaultText = lib.literalExpression "the zstd binary only";
        description = "Provides bin/zstd for .zst packages (xz and gzip are busybox applets).";
      };
      mkPackage = mkOption {
        type = types.raw;
        readOnly = true;
        default = mkUpdatePackage;
        defaultText = lib.literalExpression "function";
        description = ''
          `{ image, version, ukis ? [ ], compression ? "zstd" }`: a derivation with the layout
          of ab-image's sysupdate-package: the file `image` (a store path of a file), named as
          `update.image` with @v = version, compressed, plus UKIs (each a store path, named
          as `uki.pattern`, or `{ file, name }`) and SHA256SUMS.
        '';
      };
    };

    services = mkOption {
      type = types.attrsOf (types.submodule serviceModule);
      default = { };
      description = "Services: supervised daemons and oneshots.";
    };
  };

  config = mkIf cfg.enable (mkMerge [
    # the A/B image of this repo (machines/common/ab-image.nix) would otherwise bring systemd-sysupdate
    (lib.optionalAttrs (options ? abImage) { abImage.systemdSysupdate.enable = mkDefault false; })
    {
      assertions =
        [
          {
            assertion = !(cfg.stubSystemd && cfg.initrdUsesUdev);
            message = ''
              busyboxInit.stubSystemd = true cannot be combined with a scripted initrd that uses
              udev: nixpkgs stage 1 copies udev from systemd.package. Use the real systemd.package
              (stubSystemd = false), or an initrd without udev (busyboxInit.initrdUsesUdev = false).
            '';
          }
          {
            assertion = lib.all validEtcMode etcEntries;
            message = "busyboxInit: an environment.etc entry has a mode that is neither symlink, direct-symlink nor octal: ${
              lib.concatMapStringsSep ", " (e: e.target) (lib.filter (e: !validEtcMode e) etcEntries)
            }";
          }
          {
            assertion = !(sortedOneshots ? cycle);
            message = "busyboxInit.services: the oneshots form a dependency cycle: ${
              lib.concatStringsSep " -> " (sortedOneshots.cycle or [ ])
            }";
          }
          {
            assertion = lib.all (s: s.size == null) config.swapDevices;
            message = "busyboxInit: swap files (swapDevices.*.size) are not supported, use a partition or zramSwap.";
          }
          {
            assertion = config.users.mutableUsers == false;
            message = "busyboxInit: users.mutableUsers must be false (static users, built with userborn).";
          }
        ]
        ++ lib.concatLists (
          lib.mapAttrsToList (
            n: s:
            let
              unknown = lib.filter (d: !(oneshots ? ${d})) s.after;
              earlyOnLate = lib.filter (d: oneshots ? ${d} && oneshots.${d}.stage == "late") s.after;
            in
            [
              {
                assertion = unknown == [ ];
                message = "busyboxInit.services.${n}.after names ${lib.concatStringsSep ", " unknown}, which are not enabled oneshot services (daemons cannot be waited for).";
              }
              {
                assertion = !(s.type == "oneshot" && s.stage == "early" && earlyOnLate != [ ]);
                message = "busyboxInit.services.${n} is an early oneshot but is after the late oneshot ${lib.concatStringsSep ", " earlyOnLate}.";
              }
              {
                assertion = s.group == null || s.user != null;
                message = "busyboxInit.services.${n}.group needs a user.";
              }
            ]
          ) enabledServices
        )
        ++ lib.optionals (!cfg.allowDynamicIds) (
          (lib.mapAttrsToList (n: u: {
            assertion = u.uid != null;
            message = "busyboxInit: users.users.${n}.uid must be set (ids are static; busyboxInit.allowDynamicIds = true to allow).";
          }) (lib.filterAttrs (_: u: u.enable) config.users.users))
          ++ (lib.mapAttrsToList (n: g: {
            assertion = g.gid != null;
            message = "busyboxInit: users.groups.${n}.gid must be set (ids are static; busyboxInit.allowDynamicIds = true to allow).";
          }) config.users.groups)
        );

      warnings =
        let
          ignored = lib.attrNames (
            lib.filterAttrs (_: s: s.enable && (s.wantedBy or [ ]) != [ ]) config.systemd.services
          );
        in
        lib.optional (ignored != [ ]) ''
          busyboxInit ignores these enabled systemd services: ${lib.concatStringsSep ", " ignored}
        '';

      # --- boot ---------------------------------------------------------------
      boot.initrd.systemd.enable = mkForce false;
      system.build.bootStage2 = mkForce stage2;
      system.systemBuilderCommands = "ln -s ${initDir} $out/busybox-init";
      system.build.etc = mkForce etcDrv;
      system.etc.overlay.enable = mkForce false;

      # --- no systemd, no activation script, no perl ----------------------------
      systemd.package = mkIf cfg.stubSystemd (mkForce systemdStub);
      system.activatable = mkDefault false;
      system.switch.enable = mkDefault false;
      services.dbus.enable = mkForce false;
      services.udev.enable = mkForce false;
      systemd.oomd.enable = mkDefault false;
      systemd.coredump.enable = mkDefault false;
      environment.corePackages = mkForce [ ];
      programs.bash.enable = mkDefault false;
      environment.usrbinenv = mkDefault "${bb}/bin/env";
      environment.binsh = mkDefault "${bb}/bin/sh";
      # systemd based daemons that would need dynamic ids; udhcpc is the client.
      networking.dhcpcd.enable = mkDefault false;
      networking.useDHCP = mkDefault false;
      networking.resolvconf.enable = mkDefault false;
      services.nscd.enable = mkDefault false;
      system.nssModules = mkForce [ ]; # nss-systemd
      environment.shell.enable = mkDefault false;
      users.defaultUserShell = mkDefault bb;
      system.forbiddenDependenciesRegexes = [
        "perl"
        "bash-interactive"
      ]
      ++ lib.optional cfg.stubSystemd "systemd-[0-9]";

      # --- users: userborn writes passwd, group and shadow at build time --------
      services.userborn = {
        enable = true;
        static = true;
        package = mkDefault pkgs.buildPackages.userborn;
      };
      users.mutableUsers = mkDefault false;

      # nixos/minification.nix forces systemPackages; a higher priority keeps busybox in sw/bin
      environment.systemPackages = lib.mkOverride 40 ([ bb ] ++ lib.optional upd.enable bbUpdate);

      busyboxInit.dirs =
        {
          "/var/empty".mode = mkDefault "0555";
          "/var/log" = { };
          "/var/lib" = { };
          "/root".mode = mkDefault "0700";
        }
        // lib.mapAttrs' (
          _: u:
          lib.nameValuePair (toString u.home) {
            mode = mkDefault u.homeMode;
            user = mkDefault u.name;
            group = mkDefault u.group;
          }
        ) (lib.filterAttrs (_: u: u.enable && u.createHome && toString u.home != "/var/empty") config.users.users);

      # --- inittab and mdev.conf -------------------------------------------------
      environment.etc.inittab.text =
        lib.concatLines (
          [
            "::sysinit:/run/current-system/busybox-init/run-oneshots early"
            "::respawn:${bb}/bin/env PATH=${bb}/bin ${bb}/bin/runsvdir -P /run/service"
            "::once:/run/current-system/busybox-init/run-oneshots late"
          ]
          ++ map (
            g:
            if g.login then
              "${g.tty}::respawn:${bb}/bin/getty -L -l ${bb}/bin/login ${toString g.baud} ${g.tty} ${g.term}"
            else
              "${g.tty}::respawn:-${bb}/bin/sh"
          ) gettys
          ++ [
            "::ctrlaltdel:${bb}/bin/reboot"
            "::shutdown:/run/current-system/busybox-init/stop"
            "::restart:${bb}/bin/init"
          ]
        );

      # Login shells (the console shell "-sh" of inittab, and login) read this; without it ash
      # falls back to a PATH of directories that do not exist here.
      environment.etc.profile.text = ''
        export PATH=/run/current-system/sw/bin
      '';

      environment.etc."mdev.conf".text = lib.concatLines (
        [
          "null 0:0 666"
          "zero 0:0 666"
          "full 0:0 666"
          "random 0:0 444"
          "urandom 0:0 444"
          "tty 0:5 666"
          "ptmx 0:5 666"
        ]
        ++ lib.optional cfg.devices.diskLinks "-(mmcblk.*|sd.*|vd.*|nvme.*|mtdblock.*|ubi.*) 0:0 660 *${mdevSh}"
        ++ [ cfg.mdevRules ]
      );

      busyboxInit.services = mkMerge [
        (mkIf cfg.syslog.enable {
          syslogd = {
            log = "console";
            script = "exec syslogd -n -C${toString cfg.syslog.bufferKiB}${
              lib.optionalString (cfg.syslog.file != null) " -O ${lib.escapeShellArg cfg.syslog.file}"
            }${lib.optionalString (cfg.syslog.remote != null) " -R ${lib.escapeShellArg cfg.syslog.remote}"}";
          };
          klogd = mkIf cfg.syslog.klogd {
            log = "console";
            script = "exec klogd -n";
          };
        })
        (mkIf (upd.enable && upd.auto) {
          bb-update = {
            description = "automatic update (bb-update install)";
            path = [ bbUpdate ];
            script = ''
              sleep 60
              while :; do
                bb-update install || true
                sleep ${toString upd.interval}
              done
            '';
          };
        })
        (lib.listToAttrs (
          map (
            i:
            lib.nameValuePair "udhcpc-${i}" {
              description = "DHCP client of ${i}";
              script = ''
                while [ ! -e /sys/class/net/${i} ]; do sleep 2; done
                ip link set ${i} up
                exec udhcpc -f -i ${i} -s ${udhcpcScript} -S
              '';
            }
          ) cfg.dhcp.interfaces
        ))
        (mkIf cfg.zram.enable {
          zram = {
            type = "oneshot";
            description = "zram swap";
            script = ''
              modprobe -q zram || true
              [ -e /sys/block/zram0 ] || exit 1
              echo ${lib.escapeShellArg cfg.zram.algorithm} > /sys/block/zram0/comp_algorithm 2>/dev/null
              kb=0
              while read -r k v u; do
                [ "$k" = MemTotal: ] && kb=$v
              done < /proc/meminfo
              echo $((kb * ${toString cfg.zram.memoryPercent} / 100 * 1024)) > /sys/block/zram0/disksize
              mkswap /dev/zram0
              swapon -p ${toString cfg.zram.priority} /dev/zram0
            '';
          };
        })
      ];
    }
  ]);
}
