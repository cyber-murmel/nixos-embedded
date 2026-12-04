# Builds the Armada 3720 SPI NOR boot image (flash-image.bin):
# Marvell TIM + WTMI (CM3 firmware, DDR init) + TF-A (BL1/BL2/BL31) + mainline U-Boot (BL33).
# The Armada 3720 Boot ROM can't boot from microSD, so the image is shipped on the SD card's
# ESP (partition 1) and written to SPI once with `bubt` (see README).
{ pkgs }:

let
  inherit (pkgs) buildPackages;

  # Marvell's DDR init / image tools. TF-A requires both to be git checkouts.
  a3700-utils = pkgs.fetchFromGitHub {
    owner = "MarvellEmbeddedProcessors";
    repo = "A3700-utils-marvell";
    rev = "a3e1c67bb378e1d8a938e1b826cb602af83628d2";
    hash = "sha256-pidCdPllGrkpQuyy+96kcjFwi6N7974AyHnqAljXLBs=";
  };

  mv-ddr = pkgs.fetchFromGitHub {
    owner = "MarvellEmbeddedProcessors";
    repo = "mv-ddr-marvell";
    rev = "7bcb9dc7ea7fa233bf96bd0350a4ec7c205e342e";
    hash = "sha256-ONtsZKDW5RZzSvjZWC3AdIKOFwZ+P90TIhxJgdvuGV0=";
  };

  cmPrefix = pkgs.pkgsCross.arm-embedded.stdenv.cc.targetPrefix;
  prefix = pkgs.stdenv.cc.targetPrefix;
in
{
  # name:        suffix of the installed file (flash-image-<name>.bin)
  # defconfig:   U-Boot defconfig
  # ddrTopology: A3700-utils tim/ddr/DDR_TOPOLOGY_<n>.txt, must match the board's RAM
  # clocks:      CPU_600_DDR_600 | CPU_800_DDR_800 | CPU_1000_DDR_800 | CPU_1200_DDR_750;
  #              800 MHz works on every chip grade, raise it for C100/C120 parts
  mkFlashImage =
    {
      name,
      defconfig,
      ddrTopology,
      clocks ? "CPU_800_DDR_800",
    }:
    let
      uboot = pkgs.buildUBoot {
        inherit defconfig;
        extraMeta.platforms = [ "aarch64-linux" ];
        filesToInstall = [ "u-boot.bin" ];
      };
    in
    pkgs.buildArmTrustedFirmware {
      platform = "a3700";
      pname = "espressobin-flash-image-${name}";

      nativeBuildInputs = [
        pkgs.pkgsCross.arm-embedded.stdenv.cc # WTMI (Cortex-M3)
        buildPackages.openssl
        buildPackages.git
        buildPackages.perl
        buildPackages.which
      ];

      # Pass the aarch64 toolchain through the environment instead of make arguments:
      # command-line variables propagate into the Marvell sub-makes and would override
      # their own `CC = gcc` (host tools) and `CC = $(CROSS_CM3)gcc` (WTMI).
      makeFlags = [
        "PLAT=a3700"
        "CROSS_COMPILE=${prefix}"
        "CROSS_CM3=${cmPrefix}"
        "CRYPTOPP_LIBDIR=${buildPackages.cryptopp.out}/lib"
        "USE_COHERENT_MEM=0"
        "FIP_ALIGN=0x100"
        "CLOCKSPRESET=${clocks}"
        "DDR_TOPOLOGY=${toString ddrTopology}"
        "BL33=${uboot}/u-boot.bin"
        "mrvl_flash"
      ];

      preBuild = ''
        export CC=${prefix}cc LD=${prefix}cc AS=${prefix}cc OC=${prefix}objcopy OD=${prefix}objdump

        # TBB includes <INCDIR/file.h> through a macro, so keep the path free of odd tokens
        ln -s ${buildPackages.cryptopp.dev}/include/cryptopp $NIX_BUILD_TOP/cryptopp

        # TF-A checks these with $(value ...), so they must be literal paths
        makeFlagsArray+=(
          WTP=$NIX_BUILD_TOP/wtp
          MV_DDR_PATH=$NIX_BUILD_TOP/mv-ddr
          CRYPTOPP_INCDIR=$NIX_BUILD_TOP/cryptopp
        )

        export GIT_AUTHOR_DATE="1970-01-01T00:00:00Z" GIT_COMMITTER_DATE="1970-01-01T00:00:00Z"
        for d in wtp:${a3700-utils} mv-ddr:${mv-ddr}; do
          dst=$NIX_BUILD_TOP/''${d%%:*}
          cp -r ''${d#*:} $dst
          chmod -R u+w $dst
          patchShebangs --build $dst
          # GCC 15 defaults to C23, where WTMI's `typedef int bool` is an error
          [ ! -d $dst/wtmi ] || sed -i 's/^CFLAGS\( *\)= /CFLAGS\1= -std=gnu11 /' $dst/wtmi/*/Makefile
          # binutils >= 2.46 rejects `bl <absolute address>`; jump to the WTMI image at the
          # start of SRAM through a (Thumb) function pointer instead
          [ ! -d $dst/wtmi ] || substituteInPlace $dst/wtmi/sys_init/main.c \
            --replace-fail '__asm__ volatile("bl 0x1fff0000\n");' '((void (*)(void))0x1fff0001)();'
          git -C $dst init -q
          git -C $dst add -A
          git -C $dst -c user.name=nix -c user.email=nix@localhost commit -qm source
        done
      '';

      filesToInstall = [ "build/a3700/release/flash-image.bin" ];
      postInstall = ''
        mv $out/flash-image.bin $out/flash-image-${name}.bin
      '';

      passthru = { inherit uboot; };
      extraMeta.platforms = [ "aarch64-linux" ];
    };
}
