# The Linux boot pieces of the ESP32-S31-Function-CoreBoard-1 (ESP32-S31, two RISC-V harts,
# rv32ima, no FPU, ilp32): hart 0 runs Zephyr, hart 1 runs OpenSBI and Linux from PSRAM.
#
# This is the same build as scripts/build-nobr.sh of the Linux port
# (https://github.com/annoyedmilk/esp32-s31-linux plus the 13 commits of the branch zephyr-host in
# ../esp32-s31-linux-patches), with the inputs fetched and pinned instead of taken from a checkout.
# zephyr.bin (hart 0) comes from an external esp-sdr build and is not built here.
#
#   nix-build machines/esp32s31-coreboard1/pkgs -A flash
{
  nixpkgs ? import ../../../nixpkgs.nix,
  # Path of the zephyr.bin of an external esp-sdr build (hart 0). Null: flash/ has no copy of it.
  zephyrBin ? null,
}:

let
  host = import nixpkgs { };

  # The userland target: musl, soft float, as the rootfs of the board.
  cross = import nixpkgs { crossSystem = import ../platform.nix; };

  # The Linux port at the upstream commit the patches are made against. The submodules are fetched
  # one by one: the Buildroot submodule is not needed.
  upstream = host.fetchFromGitHub {
    owner = "annoyedmilk";
    repo = "esp32-s31-linux";
    rev = "3e1799822ab0c94955ca6743dc7d186a397224fe";
    sha256 = "130gc2q5jf9yvp2pz41kf0nksa7210ggj9rxnv8yjvqf6hbj287c";
  };
  opensbiSrc = host.fetchFromGitHub {
    owner = "riscv-software-src";
    repo = "opensbi";
    rev = "cbf9f6734dd85a982c63e3cb5db7ffe09da839ca";
    sha256 = "1dcsh8p5pi75ji3qi2p7nbcaq1q35p1l8p4bflldxqsyirvfq5fx";
  };
  hostedSrc = host.fetchFromGitHub {
    owner = "espressif";
    repo = "esp-hosted-linux";
    rev = "48369ec75c9f6fdd8060b8f249705a4f19a5cb45";
    sha256 = "003f4rxmsw5pshmi8ny1z0m53m39h45vdcv4hhczzq6q4v1im73c";
  };

  # git format-patch 3e17998..zephyr-host of the local clone. To add a commit, regenerate the
  # directory (the glob picks it up) and set `epoch` below to the committer time of the new last commit.
  patchDir = ../esp32-s31-linux-patches;
  src = host.applyPatches {
    name = "esp32-s31-linux-src";
    src = upstream;
    patches = map (n: patchDir + "/${n}") (
      builtins.attrNames (
        host.lib.filterAttrs (n: t: t == "regular" && host.lib.hasSuffix ".patch" n) (
          builtins.readDir patchDir
        )
      )
    );
  };

  # Time stamp of the kernel build and the user of its banner: the date of the last of the patches
  # (git log -1 --format=%ct), so that the Image does not change with the build time.
  epoch = "1796511555";

  # The kernel release of linux/ (defconfig: BR2_LINUX_KERNEL_CUSTOM_VERSION_VALUE).
  kernelVersion = "7.3.5";
  kernelTarball = host.fetchurl {
    url = "https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-${kernelVersion}.tar.xz";
    sha256 = "8f293f83d54f0b7b9be56863ebc5e4ea79d73e530b4ae55c572be97ef39f0990";
  };
  # linux.config builds regulatory.db into the kernel (CONFIG_EXTRA_FIRMWARE).
  regdbName = "wireless-regdb-2026.09.03";
  regdb = host.fetchurl {
    url = "https://cdn.kernel.org/pub/software/network/wireless-regdb/${regdbName}.tar.xz";
    sha256 = "b22e0901227b820cd1c280abe681a15b773a5103a5e10dc442e94ebb34cbf58d";
  };

  # A cross compiler without a libc: neither the kernel nor OpenSBI links one. They are freestanding,
  # so no fortify, PIE or stack protector from the wrapper.
  cc = cross.stdenvNoLibc.cc;
  firmwareStdenv = host.stdenv;

  opensbi = firmwareStdenv.mkDerivation {
    name = "esp32s31-opensbi";
    inherit src;
    nativeBuildInputs = [
      cc
      host.gnumake
      host.python3
    ];
    hardeningDisable = [ "all" ];
    dontConfigure = true;
    dontFixup = true;
    buildPhase = ''
      runHook preBuild
      top=$PWD
      cp -R ${opensbiSrc} opensbi-src
      chmod -R u+w opensbi-src
      patchShebangs opensbi-src/scripts
      for p in opensbi/patches/*.patch; do
        patch -d opensbi-src -p1 -F0 -s <"$p" || { echo "$p does not apply" >&2; exit 1; }
      done
      # Zephyr on hart 0 (ESP32S31_HOST=zephyr). An uncached frame buffer with the LCD, else the
      # USB console, as the Makefile of the port.
      if grep -q '^CONFIG_ESP_CONSOLE_SECONDARY_NONE=y' bootloader/sdkconfig.defaults.coreboard1; then
        fb=1 usb=0
      else
        fb=0 usb=1
      fi
      make -C opensbi-src -j$NIX_BUILD_CORES PLATFORM_DIR="$top/opensbi/platform" PLATFORM=esp32s31 \
        O="$top/build" CROSS_COMPILE=${cc.targetPrefix} \
        ESP32S31_HOST=zephyr ESP32S31_FB_UNCACHED=$fb ESP32S31_USB_SERIAL_JTAG_CONSOLE=$usb
      runHook postBuild
    '';
    installPhase = ''
      mkdir -p $out
      cp build/platform/esp32s31/firmware/fw_jump.bin build/platform/esp32s31/firmware/fw_jump.elf $out/
    '';
  };

  # cmdline: null keeps the CONFIG_CMDLINE of the port (root=PARTUUID=45533331-02, the stick of its
  # genimage.cfg). The command line is built into the Image (CONFIG_CMDLINE_FORCE=y: neither the
  # bootargs of the device tree nor anything Zephyr passes is used), so a root that is found by
  # another name needs its own Image.
  #
  # ncm: the USB port as a CDC-NCM gadget (ncm-patches/, a kernel config for the gadget, the NFS root and
  # the IP autoconfiguration). The port is device only then: no USB stick, no host devices.
  mkKernelWith =
    {
      cmdline,
      ncm ? false,
    }:
    firmwareStdenv.mkDerivation {
    name =
      "esp32s31-linux-${kernelVersion}"
      + host.lib.optionalString (cmdline != null) "-cmdline"
      + host.lib.optionalString ncm "-ncm";
    inherit src;
    nativeBuildInputs = [
      cc
      host.gnumake
      host.bc
      host.flex
      host.bison
      host.openssl
      host.elfutils
      host.perl
      host.python3
      host.cpio
      host.xz
      host.rsync
      host.ncurses
      host.pkg-config
    ];
    hardeningDisable = [ "all" ];
    dontConfigure = true;
    dontFixup = true;
    buildPhase = ''
      runHook preBuild
      top=$PWD
      # The version and fragments here must match what build-nobr.sh reads from the defconfig.
      defconfig=$top/br2-external/configs/coreboard1_defconfig
      dver=$(sed -n 's/^BR2_LINUX_KERNEL_CUSTOM_VERSION_VALUE="\(.*\)"/\1/p' $defconfig)
      dfrags=$(sed -n 's/^BR2_LINUX_KERNEL_CONFIG_FRAGMENT_FILES="\(.*\)"/\1/p' $defconfig |
        sed 's|$(BR2_EXTERNAL_ESP32S31_PATH)/board/esp32s31/||g')
      if [ "$dver" != "${kernelVersion}" ]; then
        echo "defconfig has kernel $dver, pkgs/default.nix has ${kernelVersion}: update kernelVersion and the tarball hash" >&2
        exit 1
      fi
      if [ "$dfrags" != "linux-headless.fragment linux-coreboard1.fragment" ]; then
        echo "defconfig fragments are '$dfrags', pkgs/default.nix merges linux-headless.fragment linux-coreboard1.fragment: update the merge_config call" >&2
        exit 1
      fi
      fw=$top/firmware
      mkdir -p $fw
      tar -C $fw --strip-components=1 -xf ${regdb} ${regdbName}/regulatory.db

      ksrc=$top/linux-${kernelVersion}
      tar -C $top -xf ${kernelTarball}
      chmod -R u+w $ksrc
      patchShebangs $ksrc/scripts $ksrc/tools
      # Buildroot order: the extension and linux/ before the patches.
      tar -C linux --exclude=./patches --exclude='._*' --exclude=.DS_Store -cf - . |
        tar -C $ksrc -xf -
      ehd=$ksrc/drivers/net/wireless/espressif/esp_hosted
      mkdir -p $ehd
      cp -R ${hostedSrc}/host/*.c ${hostedSrc}/host/include shared/esp32s31-hosted-shm.h $ehd/
      chmod -R u+w $ehd
      for p in linux/patches/*.patch; do
        patch -d $ksrc -p1 -F0 -s <"$p" || { echo "$p does not apply" >&2; exit 1; }
      done
      ${host.lib.optionalString ncm ''
        for p in ${ncmPatchDir}/*.patch; do
          patch -d $ksrc -p1 -F0 -s <"$p" || { echo "$p does not apply" >&2; exit 1; }
        done
      ''}

      # The custom config with the fragments of the board merged over it, olddefconfig.
      kout=$top/kernel
      mkdir -p $kout
      b=br2-external/board/esp32s31
      kmake="make -C $ksrc O=$kout ARCH=riscv CROSS_COMPILE=${cc.targetPrefix} WERROR=0 \
        KBUILD_BUILD_VERSION=1 KBUILD_BUILD_USER=buildroot KBUILD_BUILD_HOST=buildroot"
      cp $b/linux.config $kout/.config
      (cd $ksrc && KCONFIG_CONFIG=$kout/.config scripts/kconfig/merge_config.sh -m $kout/.config \
        $top/$b/linux-headless.fragment $top/$b/linux-coreboard1.fragment >$kout/merge.log)
      $ksrc/scripts/config --file $kout/.config --set-str EXTRA_FIRMWARE_DIR "$fw"
      ${host.lib.optionalString (cmdline != null) ''
        grep -q '^CONFIG_CMDLINE_FORCE=y' $kout/.config || { echo "CMDLINE_FORCE is not set: the command line would not be used" >&2; exit 1; }
        $ksrc/scripts/config --file $kout/.config --set-str CMDLINE ${host.lib.escapeShellArg cmdline}
      ''}
      ${host.lib.optionalString ncm ''
        # The gadget side of dwc2 (the host side stays off: the device tree sets peripheral), the
        # legacy g_ncm gadget built in, the NFS root and ip= (the IP autoconfiguration of the kernel).
        c="$ksrc/scripts/config --file $kout/.config"
        $c -e USB_GADGET -d USB_DWC2_HOST -d USB_DWC2_DUAL_ROLE -e USB_DWC2_PERIPHERAL
        $c -e USB_G_NCM -e IP_PNP -e NFS_FS -e NFS_V3 -e ROOT_NFS -d NFS_V4 -e SUNRPC
        $c -e NETWORK_FILESYSTEMS
        # No USB host stack: the port is a device only, so no hub, storage, SCSI or usbnet code
        # (the dependent options drop out in olddefconfig). The RAM and Image size effect is not measured yet.
        $c -d USB -d USB_STORAGE -d SCSI
      ''}
      $kmake olddefconfig
      ${host.lib.optionalString ncm ''
        for o in USB_GADGET USB_DWC2_PERIPHERAL USB_G_NCM IP_PNP NFS_FS NFS_V3 ROOT_NFS PHY_ESP32S31_USB; do
          grep -q "^CONFIG_$o=y" $kout/.config || { echo "CONFIG_$o is not y after olddefconfig" >&2; exit 1; }
        done
      ''}

      export SOURCE_DATE_EPOCH=${epoch}
      export KBUILD_BUILD_TIMESTAMP=$(LC_ALL=C TZ=UTC date -d "@$SOURCE_DATE_EPOCH")
      $kmake -j$NIX_BUILD_CORES Image
      cp $kout/arch/riscv/boot/Image $top/Image
      # The size manifest of the loader: the project's own tool.
      python3 $b/mklinuxsize.py $top/Image $top/linux.size
      cp $kout/.config $top/config
      cat $kout/include/config/kernel.release
      runHook postBuild
    '';
    installPhase = ''
      mkdir -p $out
      cp Image linux.size config $out/
    '';
  };

  mkKernel = cmdline: mkKernelWith { inherit cmdline; };
  ncmPatchDir = ../ncm-patches;
  kernel = mkKernel null;

  # The NixOS machine (machines/esp32s31-coreboard1/sd-image.nix): the root is found by the GPT name
  # of the partition (the two slots swap names on an update), whatever disk it is on.
  stickCmdline = "earlycon=sbi console=ttyS0,115200 clk_ignore_unused root=PARTLABEL=root rootfstype=ext4 rootwait rootflags=errors=remount-ro rw";
  kernel-stick = mkKernel stickCmdline;

  # The USB port as a gadget (CDC-NCM) and the root over NFS from the HIL runner (README, "USB gadget"). The
  # command line is built into the Image: the MACs of g_ncm (locally administered) and the address
  # of ip= are fixed here, and the server side (10.31.0.1, /srv/s31) is in the README.
  ncmCmdline = "earlycon=sbi console=ttyS0,115200 clk_ignore_unused g_ncm.dev_addr=02:53:31:00:00:02 g_ncm.host_addr=02:53:31:00:00:01 root=/dev/nfs nfsroot=10.31.0.1:/srv/s31,v3,tcp,nolock ip=10.31.0.2::10.31.0.1:255.255.255.0:esp32s31:usb0:off rw rootwait";
  kernel-ncm = mkKernelWith {
    cmdline = ncmCmdline;
    ncm = true;
  };

  # zsdr_cat and zsdr_tcp for /dev/zsdr0, static.
  zsdr-tools = cross.stdenv.mkDerivation {
    name = "zsdr-tools";
    inherit src;
    sourceRoot = "${src.name}/tools/zsdr";
    dontConfigure = true;
    makeFlags = [
      "STATIC=1"
      "CROSS_COMPILE=${cross.stdenv.cc.targetPrefix}"
      "KHEADERS=${cross.linuxHeaders}/include"
    ];
    installPhase = ''
      install -Dm755 zsdr_cat zsdr_tcp -t $out/bin
    '';
  };

  # A static busybox of the target, as the smoke test that the userland builds for this ABI.
  # rv32 has no settimeofday syscall (64 bit time only), which hwclock of busybox 1.37 needs.
  busybox = cross.busybox.override {
    enableStatic = true;
    extraConfig = ''
      CONFIG_HWCLOCK n
    '';
  };

  # What to write to the flash with esptool.py (offsets of the partition table of the loader).
  # zephyr.bin (0x2000) is the build of the user: it is in the directory only when given.
  mkFlash =
    name: kernel:
    host.runCommand name { } ''
      mkdir -p $out
      cp ${opensbi}/fw_jump.bin ${kernel}/Image ${kernel}/linux.size $out/
      # the flash partition of the Image is 0x780000 bytes
      size=$(stat -c %s ${kernel}/Image)
      if [ "$size" -gt $((0x780000)) ]; then
        echo "the Image is $size bytes, more than the 0x780000 of its flash partition" >&2
        exit 1
      fi
      ${host.lib.optionalString (zephyrBin != null) "cp ${zephyrBin} $out/zephyr.bin"}
      cat >$out/flash.txt <<'EOT'
      # esptool.py write_flash offsets of the CoreBoard-1:
      ${
        if zephyrBin != null then
          "0x2000   zephyr.bin"
        else
          "# 0x2000   zephyr.bin   (not given: nix-build -A flash --arg zephyrBin ./zephyr.bin)"
      }
      0x220000 fw_jump.bin
      0x2A0000 Image
      0xA1F000 linux.size
      EOT
    '';
  flash = mkFlash "esp32s31-coreboard1-flash" kernel;
  flash-stick = mkFlash "esp32s31-coreboard1-flash-stick" kernel-stick;
  flash-ncm = mkFlash "esp32s31-coreboard1-flash-ncm" kernel-ncm;
in
{
  inherit
    cross
    opensbi
    kernel
    zsdr-tools
    busybox
    flash
    kernel-stick
    flash-stick
    kernel-ncm
    flash-ncm
    kernelVersion
    ;
}
