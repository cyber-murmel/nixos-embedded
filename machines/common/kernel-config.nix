# Board-independent kernel options of the A/B appliance images (machines/common/ab-image.nix),
# for kernels built from a board defconfig with `enableCommonConfig = false`.
# Usage: structuredExtraConfig = import ../common/kernel-config.nix { inherit lib; } // { ... };
{ lib }:

with lib.kernel;
{
  # UEFI boot via U-Boot (systemd-boot + UKI)
  EFI = yes;
  EFI_STUB = yes;
  DMI = yes;
  DMIID = yes;

  # Storage and filesystems for the A/B image
  MMC = yes;
  MMC_BLOCK = yes;
  EFI_PARTITION = yes;
  MSDOS_PARTITION = yes;
  EXT4_FS = yes;
  VFAT_FS = yes;
  NLS_CODEPAGE_437 = yes;
  NLS_ISO8859_1 = yes;
  SQUASHFS = yes;
  SQUASHFS_ZLIB = yes;
  SQUASHFS_XZ = yes;
  SQUASHFS_ZSTD = yes;
  SQUASHFS_LZ4 = yes;
  BLK_DEV_INITRD = yes;
  RD_GZIP = yes;
  RD_ZSTD = yes;

  # NixOS installs hardware.firmware zstd compressed (hardware.firmwareCompression)
  FW_LOADER_COMPRESS = yes;
  FW_LOADER_COMPRESS_ZSTD = yes;

  # systemd requirements
  AUTOFS_FS = yes;
  FHANDLE = yes;
  TMPFS = yes;
  TMPFS_POSIX_ACL = yes;
  TMPFS_XATTR = yes;
  DEVTMPFS = yes;
  INOTIFY_USER = yes;
  SIGNALFD = yes;
  TIMERFD = yes;
  EPOLL = yes;
  SECCOMP = yes;
  SECCOMP_FILTER = yes;
  BPF_SYSCALL = yes;
  CGROUPS = yes;
  CGROUP_BPF = yes;
  MEMCG = yes;
  NAMESPACES = yes;
  USER_NS = yes;
  PID_NS = yes;
  NET_NS = yes;
  UTS_NS = yes;
  IPC_NS = yes;
  CRYPTO_USER_API_HASH = yes;
  CRYPTO_HMAC = yes;
  CRYPTO_SHA256 = yes;
  UNIX = yes;
  IP_MULTICAST = yes; # mDNS (Avahi)
  IPV6 = yes;
  OVERLAY_FS = yes; # /etc overlay (perlless profile)
  EROFS_FS = yes; # /etc overlay metadata image
  EROFS_FS_XATTR = yes;
  EROFS_FS_POSIX_ACL = yes;
  EROFS_FS_SECURITY = yes;
  BLK_DEV_LOOP = yes; # also mounts the store slot files (abImage.slots = "file")
  IKCONFIG = yes;
  IKCONFIG_PROC = yes;
}
