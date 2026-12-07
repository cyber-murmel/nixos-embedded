# QEMU test of nixos/busybox-init.nix (design: nixos/busybox-init.md, section 7).
#
#   nix-build nixos/tests/busybox-init.nix                  # all cases
#   nix-build nixos/tests/busybox-init.nix -A s31           # one case
#   nix-build nixos/tests/busybox-init.nix -A split-store
#   nix-build nixos/tests/busybox-init.nix -A lowmem
#
# Cases (x86_64, a tiny kernel with virtio, ext4 and squashfs built in; KVM when the build
# sandbox has /dev/kvm, TCG otherwise):
#   s31          no initrd: the kernel mounts a single ext4 root (the store is on it), the stub
#                systemd is on. Also checks that the closure has no perl, systemd, bash or
#                util-linux.
#   split-store  scripted initrd mounts the ext4 root and a squashfs /nix/store disk and hands
#                over with init=; stubSystemd off (the initrd uses the real udev).
#   lowmem       the s31 shape with about 12 MiB RAM (lowmem-32: QEMU -m 32M); a measurement, not a pass/fail (the test only
#                fails when the system does not reach the self-test).
# Each result has serial.log, qemu.status, fsck.log and report.txt (the host side check is
# nixos/tests/busybox-init-check.py, which can be run on a serial.log again by hand).
{
  system ? "x86_64-linux",
}:

let
  np = import ../../nixpkgs.nix;
  pkgs = import np { inherit system; };
  inherit (pkgs) lib;

  # x86_64 kernel for the tests: tinyconfig plus what the shapes need, everything built in
  # (the stock kernel has virtio and ext4 as modules, which would need an initrd).
  kernel = pkgs.linux_6_18.override {
    defconfig = "tinyconfig";
    enableCommonConfig = false;
    autoModules = false;
    ignoreConfigErrors = true;
    structuredExtraConfig =
      with lib.kernel;
      {
        MODULES = yes; # NixOS installs a modules tree and expects one
        "64BIT" = yes;
        PRINTK = yes;
        TTY = yes;
        SERIAL_8250 = yes;
        SERIAL_8250_CONSOLE = yes;
        PCI = yes;
        BLOCK = yes;
        BLK_DEV = yes;
        VIRTIO_MENU = yes;
        VIRTIO = yes;
        VIRTIO_PCI = yes;
        VIRTIO_BLK = yes;
        MISC_FILESYSTEMS = yes; # the menu of squashfs
        PARTITION_ADVANCED = yes;
        EFI_PARTITION = yes;
        MSDOS_PARTITION = yes;
        EXT4_FS = yes;
        SQUASHFS = yes;
        SQUASHFS_XZ = yes;
        SQUASHFS_ZLIB = yes;
        PROC_FS = yes;
        PROC_SYSCTL = yes;
        SYSFS = yes;
        TMPFS = yes;
        DEVTMPFS = yes;
        UNIX98_PTYS = yes;
        BINFMT_ELF = yes;
        BINFMT_SCRIPT = yes;
        MULTIUSER = yes;
        FUTEX = yes;
        EPOLL = yes;
        EVENTFD = yes;
        SIGNALFD = yes;
        TIMERFD = yes;
        INOTIFY_USER = yes;
        FHANDLE = yes;
        FILE_LOCKING = yes;
        ADVISE_SYSCALLS = yes;
        POSIX_TIMERS = yes;
        SHMEM = yes;
        SYSVIPC = yes; # the busybox syslogd ring buffer is a SysV shared memory segment
        SWAP = yes;
        AIO = yes;
        NET = yes;
        INET = yes;
        UNIX = yes;
        PACKET = yes;
        NETDEVICES = yes;
        BLK_DEV_INITRD = yes;
        RD_GZIP = yes;
        RD_ZSTD = yes;
        # poweroff (ACPI S5) and a usable guest clock
        ACPI = yes;
        HYPERVISOR_GUEST = yes;
        KVM_GUEST = yes;
        RTC_CLASS = yes;
      };
  };

  tinyKernelPackages = pkgs.linuxPackagesFor kernel;

  mkSystem =
    {
      split,
      update ? null, # { version }: the update case (a GPT disk with two slots)
    }:
    (import (np + "/nixos") {
      inherit system;
      configuration =
        {
          config,
          lib,
          pkgs,
          ...
        }:
        {
          imports = [
            ../minification.nix
            ../busybox-init.nix
          ];
          nixpkgs.hostPlatform = system;
          system.stateVersion = "26.05";
          networking.hostName = "bbtest";

          boot.kernelPackages = tinyKernelPackages;
          boot.kernelParams = [ "console=ttyS0,115200n8" ];
          boot.loader.grub.enable = false;
          boot.kernelModules = lib.mkForce [ ]; # the test kernel has no modules
          boot.initrd.enable = split;
          # everything is built into the test kernel: nothing for the initrd to load
          boot.initrd.availableKernelModules = lib.mkForce [ ];
          boot.initrd.kernelModules = lib.mkForce [ ];

          fileSystems."/" = {
            device = if update != null then "/dev/disk/by-partlabel/root" else "/dev/vda";
            fsType = "ext4";
          };
          fileSystems."/nix/store" = lib.mkIf split {
            device = "/dev/vdb";
            fsType = "squashfs";
            options = [ "ro" ];
            neededForBoot = true;
          };

          users.users.root.initialPassword = "x";
          users.users.tester = {
            isSystemUser = true;
            uid = 1001;
            group = "tester";
          };
          users.groups.tester.gid = 1001;
          busyboxInit.enable = true;
          busyboxInit.console.login = "none";
          busyboxInit.syslog.bufferKiB = 16;

          # the update case: two versions of this system, the package of the other one is served
          # in the guest from a read-only disk (/dev/vdb, a squashfs with good/ and bad/)
          system.image.version = lib.mkIf (update != null) update.version;
          fileSystems."/srv/updates" = lib.mkIf (update != null) {
            device = "/dev/vdb";
            fsType = "squashfs";
            options = [ "ro" ];
          };
          environment.etc."bbtest-extra.sh" = lib.mkIf (update != null) {
            source = pkgs.replaceVars ./busybox-init-update-test.sh {
              sfdisk = "${config.busyboxInit.update.sfdisk}/bin/sfdisk";
            };
          };
          busyboxInit.update = lib.mkIf (update != null) {
            enable = true;
            url = "http://127.0.0.1:8080/good";
            image = "bbtest_@v.ext4";
            slots = [
              "/dev/vda1"
              "/dev/vda2"
            ];
            # the S31 slot selection: the command line has root=PARTLABEL=root, the new slot
            # takes that label
            activate = ''swap_labels "$OLD_DEV" "$SLOT_DEV"'';
          };

          busyboxInit.services = {
            httpd = lib.mkIf (update != null) {
              script = "exec httpd -f -p 127.0.0.1:8080 -h /srv/updates";
              log = "console";
            };
            # a daemon that logs a line each second
            hello = {
              script = ''
                i=0
                while :; do i=$((i + 1)); echo "hello-line $i"; sleep 1; done
              '';
            };
            # exits on the first start, runs on the second: proves the respawn
            crash = {
              script = ''
                if [ ! -e /run/crash.tried ]; then
                  : > /run/crash.tried
                  echo "TEST crash first start, exiting" > /dev/console
                  exit 1
                fi
                : > /run/crash.restarted
                exec sleep 100000
              '';
              restartDelay = 1;
            };
            # preStart sees path and environment (the run script exports them)
            envsvc = {
              path = [ pkgs.coreutils ];
              environment.BBTEST = "bar";
              preStart = ''
                echo "$BBTEST" > /run/prestart-env
                echo "$PATH" > /run/prestart-path
              '';
              script = "exec sleep 100000";
            };
            # runs as a normal user: the device nodes must be usable
            userdev = {
              type = "oneshot";
              user = "tester";
              group = "tester";
              script = ''
                if echo x > /dev/null && head -c 1 /dev/zero > /dev/null && [ -r /dev/urandom ]; then
                  : > /dev/shm/userdev.ok
                fi
              '';
            };
            order-a = {
              type = "oneshot";
              script = "echo a >> /run/order";
            };
            order-b = {
              type = "oneshot";
              after = [ "order-a" ];
              script = "echo b >> /run/order";
            };
            selftest = {
              type = "oneshot";
              stage = "late";
              after = [ "order-b" "userdev" ];
              script = builtins.readFile ./busybox-init-selftest.sh;
            };
          };
        };
    }).config;

  # <name>: { split, memMiB, extraAppend }
  cases = {
    s31 = {
      split = false;
      memMiB = 128;
      closureChecks = true;
    };
    split-store = {
      split = true;
      memMiB = 128;
      closureChecks = false;
    };
    # -m 64M with mem=24M leaves about 12 MiB for the system (MemTotal near 11 MiB after boot);
    # the kernel itself does not load in less than about 32 MiB of QEMU RAM
    lowmem = {
      split = false;
      memMiB = 64;
      memParam = "mem=24M";
      closureChecks = false;
    };
    lowmem-32 = {
      split = false;
      memMiB = 32;
      closureChecks = false;
    };
    # S31 like: one GPT disk, slot-a (root) and slot-b (root-spare), root=PARTLABEL=root; boots
    # version 1, updates to version 2 with bb-update, boots again (second qemu run)
    update = {
      updateCase = true;
    };
  };

  mkCase =
    name:
    {
      split,
      memMiB,
      closureChecks,
      memParam ? null,
    }:
    let
      config = mkSystem { inherit split; };
      toplevel = config.system.build.toplevel;
      rootImage =
        if split then
          pkgs.callPackage (np + "/nixos/lib/make-ext4-fs.nix") {
            inherit pkgs;
            storePaths = [ ];
            volumeLabel = "root";
            populateImageCommands = ''
              mkdir -p files/etc files/tmp files/var
            '';
          }
        else
          # /sbin/init points to the system: no init= on the command line
          config.busyboxInit.update.mkSlotImage { inherit toplevel; };
      storeImage = pkgs.callPackage (np + "/nixos/lib/make-squashfs.nix") {
        storeContents = [ toplevel ];
        fileName = "store";
      };
      closure = pkgs.closureInfo { rootPaths = [ toplevel ]; };
      append = lib.concatStringsSep " " (
        [
          "console=ttyS0"
          "root=/dev/vda"
          "rw"
          "rootwait"
          "panic=1"
        ]
        ++ lib.optional split "init=${toplevel}/init" # the initrd needs it
        ++ lib.optional (memParam != null) memParam
      );
    in
    pkgs.runCommand "busybox-init-test-${name}"
      {
        nativeBuildInputs = [
          pkgs.qemu_test
          pkgs.e2fsprogs
          pkgs.python3
        ];
        passthru = { inherit toplevel kernel; };
      }
      ''
        mkdir -p $out
        cp ${rootImage} root.img
        chmod u+w root.img
        # room for the writes of the test (the image is sized to fit its contents)
        truncate -s +64M root.img
        e2fsck -fp root.img || true
        resize2fs root.img > /dev/null
        drives="-drive file=root.img,format=raw,if=virtio,cache=unsafe"
        ${lib.optionalString split ''
          drives="$drives -drive file=${storeImage},format=raw,if=virtio,readonly=on"
        ''}

        set +e
        timeout 240 qemu-system-x86_64 \
          -machine q35 -cpu max -accel kvm -accel tcg -m ${toString memMiB}M -smp 1 \
          -display none -monitor none -no-reboot \
          -serial file:$out/serial.log \
          -kernel ${config.system.build.kernel}/${config.system.boot.loader.kernelFile} \
          ${lib.optionalString split "-initrd ${config.system.build.initialRamdisk}/${config.system.boot.loader.initrdFile}"} \
          -append "${append}" \
          $drives
        echo $? > $out/qemu.status
        set -e
        echo "qemu exit status $(cat $out/qemu.status)"
        sed -e 's/^/serial: /' $out/serial.log | tail -n 400

        # a clean power off leaves a clean file system
        { e2fsck -fn root.img; echo "e2fsck status $?"; dumpe2fs -h root.img 2>/dev/null \
            | grep -E 'Filesystem (state|features)'; } > $out/fsck.log 2>&1 || true
        cat $out/fsck.log

        ${lib.optionalString closureChecks ''
          cp ${closure}/store-paths $out/closure.txt
        ''}

        BUSYBOX_INIT_CASE=${name} \
        BUSYBOX_INIT_DIR=$out \
        python3 -I ${./busybox-init-check.py} -v 2>&1 | tee $out/report.txt
        test "''${PIPESTATUS[0]}" = 0
      '';

  mkUpdateCase =
    name:
    let
      cfg1 = mkSystem {
        split = false;
        update.version = "1";
      };
      cfg2 = mkSystem {
        split = false;
        update.version = "2";
      };
      root1 = cfg1.busyboxInit.update.mkSlotImage { toplevel = cfg1.system.build.toplevel; };
      root2 = cfg2.busyboxInit.update.mkSlotImage { toplevel = cfg2.system.build.toplevel; };
      closure = pkgs.closureInfo { rootPaths = [ cfg1.system.build.toplevel ]; };
      package = cfg1.busyboxInit.update.mkPackage {
        image = root2;
        version = "2";
      };
      kernelFile = "${cfg1.system.build.kernel}/${cfg1.system.boot.loader.kernelFile}";
      # one command line for every boot, as with Zephyr: the update swaps the labels, there is no
      # init= (/sbin/init in each slot points to its system)
      append = lib.concatStringsSep " " [
        "console=ttyS0"
        "root=PARTLABEL=root"
        "rw"
        "rootwait"
        "panic=1"
      ];
    in
    pkgs.runCommand "busybox-init-test-${name}"
      {
        nativeBuildInputs = [
          pkgs.qemu_test
          pkgs.e2fsprogs
          pkgs.util-linux
          pkgs.squashfsTools
          pkgs.python3
        ];
        passthru = {
          toplevel = cfg1.system.build.toplevel;
          toplevel2 = cfg2.system.build.toplevel;
          inherit kernel package;
        };
      }
      ''
        mkdir -p $out
        # the disk: slot-a (label root) and slot-b (label root-spare), both with version 1
        cp ${root1} root.img
        chmod u+w root.img
        big=$(stat -c %s ${root1} ${root2} | sort -n | tail -n 1)
        slot=$(( (big + 1048575) / 1048576 + 8 ))
        truncate -s $(( 2 * slot + 4 ))M disk.img
        printf 'label: gpt\nstart=1M, size=%sM, type=L, name="root"\nsize=%sM, type=L, name="root-spare"\n' \
          $slot $slot | sfdisk --quiet disk.img
        dd if=root.img of=disk.img bs=1M seek=1 conv=notrunc 2> /dev/null
        dd if=root.img of=disk.img bs=1M seek=$((1 + slot)) conv=notrunc 2> /dev/null
        rm root.img

        # the served package: good/ is version 2, bad/ a version 3 with a wrong hash in SHA256SUMS
        mkdir -p srv/good srv/bad
        cp ${package}/* srv/good/
        cp ${package}/bbtest_2.ext4.zst srv/bad/bbtest_3.ext4.zst
        printf '%064d  bbtest_3.ext4.zst
' 0 > srv/bad/SHA256SUMS
        # versions 9 and 10 (contents do not matter, only the names are compared)
        mkdir srv/ten
        echo a > srv/ten/bbtest_9.ext4.zst
        echo b > srv/ten/bbtest_10.ext4.zst
        (cd srv/ten && sha256sum * > SHA256SUMS)
        mksquashfs srv updates.sqfs -no-progress -comp gzip > /dev/null
        cat srv/good/SHA256SUMS

        run() { # <serial log> <append> <status file>
          set +e
          timeout 240 qemu-system-x86_64             -machine q35 -cpu max -accel kvm -accel tcg -m 128M -smp 1             -display none -monitor none -no-reboot             -serial file:$out/$1             -kernel ${kernelFile}             -append "$2"             -drive file=disk.img,format=raw,if=virtio,cache=unsafe             -drive file=updates.sqfs,format=raw,if=virtio,readonly=on
          echo $? > $3
          set -e
        }
        cp ${closure}/store-paths $out/closure.txt
        run serial.log "${append}" s1
        echo "boot 1: qemu exit status $(cat s1)"
        sed -e 's/^/serial: /' $out/serial.log | tail -n 150
        run serial2.log "${append}" s2
        echo "boot 2: qemu exit status $(cat s2)"
        sed -e 's/^/serial2: /' $out/serial2.log | tail -n 60
        if [ "$(cat s1)" != 0 ]; then cp s1 $out/qemu.status; else cp s2 $out/qemu.status; fi

        # both slots must have been left clean
        for i in 0 1; do
          dd if=disk.img of=part$i.img bs=1M skip=$((1 + i * slot)) count=$slot 2> /dev/null
          { e2fsck -fn part$i.img; echo "e2fsck status $?"; dumpe2fs -h part$i.img 2>/dev/null               | grep -E 'Filesystem (state|features)'; } >> $out/fsck.log 2>&1 || true
        done
        cat $out/fsck.log
        sfdisk -d disk.img > $out/partition-table.txt
        cat $out/partition-table.txt

        BUSYBOX_INIT_CASE=${name}         BUSYBOX_INIT_DIR=$out         python3 -I ${./busybox-init-check.py} -v 2>&1 | tee $out/report.txt
        test "''${PIPESTATUS[0]}" = 0
      '';

  results = lib.mapAttrs (
    n: c: if c.updateCase or false then mkUpdateCase n else mkCase n c
  ) cases;

  # prune_ukis of update.sh against fake files, no QEMU: runs with the build shell and busybox ash
  prune-unit = pkgs.runCommand "busybox-init-prune-unit" { nativeBuildInputs = [ pkgs.busybox ]; } ''
    for sh in sh "busybox sh"; do
      $sh ${./busybox-init-prune-test.sh} ${../busybox-init/update.sh}
    done
    touch $out
  '';
in
results // { inherit prune-unit; }
