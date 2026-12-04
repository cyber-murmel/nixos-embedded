# MediaTek ATF (from frank-w's mtk-atf-2026 branch): BL2 (DRAM init, 8GB DDR4)
# and the FIP (BL31 + our U-Boot as BL33) for SD card boot.
# Build flags follow build.sh / the CI workflow in that branch.
{
  stdenv,
  buildPackages,
  fetchFromGitHub,
  dtc,
  xz,
  python3,
  which,
  ubootTools,
  uboot,
}:

stdenv.mkDerivation {
  pname = "atf-mt7988-bpi-r4pro-sdmmc-8gb";
  version = "2.14.0-bpi-5ef7f37";

  src = fetchFromGitHub {
    owner = "frank-w";
    repo = "u-boot";
    rev = "5ef7f379d5d92bd5d1733c10c5fbb2019a0a14b1"; # branch mtk-atf-2026
    sha256 = "0830m2lk4f5319x77rlbqz7c03ah8izhn7hpryfg032qs14vya3v";
  };

  depsBuildBuild = [
    buildPackages.stdenv.cc
    buildPackages.openssl # fiptool
  ];
  nativeBuildInputs = [
    dtc
    xz
    python3
    which
    ubootTools # mkimage for bl2.img
  ];

  preBuild = ''
    xz -f -e -k -9 -C crc32 -c ${uboot}/u-boot.bin > u-boot.bin.xz
  '';

  makeFlags = [
    "HOSTCC=$(CC_FOR_BUILD)"
    "CROSS_COMPILE=${stdenv.cc.targetPrefix}"
    "CC=${stdenv.cc.targetPrefix}cc"
    "LD=${stdenv.cc.targetPrefix}cc"
    "AS=${stdenv.cc.targetPrefix}cc"
    "OC=${stdenv.cc.targetPrefix}objcopy"
    "OD=${stdenv.cc.targetPrefix}objdump"
    "PLAT=mt7988"
    "BOOT_DEVICE=sdmmc"
    "DRAM_USE_COMB=1"
    "DDR4_4BG_MODE=1" # 8GB variant (8X)
    "BL33=u-boot.bin.xz"
    "USE_MKIMAGE=1"
    "MKIMAGE=mkimage"
    "BUILD_STRING=nixos-bpi-r4pro-sdmmc"
  ];
  buildFlags = [
    "all"
    "fip"
  ];
  enableParallelBuilding = true;

  installPhase = ''
    runHook preInstall
    install -Dm444 build/mt7988/release/bl2.img $out/bl2.img
    install -Dm444 build/mt7988/release/fip.bin $out/fip.bin
    runHook postInstall
  '';

  hardeningDisable = [ "all" ];
  dontStrip = true;

  meta.platforms = [ "aarch64-linux" ];
}
