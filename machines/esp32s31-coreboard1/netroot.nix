# ESP32-S31-Function-CoreBoard-1: the root file system over NFS from the HIL runner, the USB port as a
# CDC-NCM gadget (the kernel attribute kernel-ncm of pkgs/default.nix, see README.md). A module on top of
# sd-image.nix and hardware-configuration.nix: no slots, no update, no data partition. /var, /tmp
# and /etc are plain directories of the NFS root (no tmpfs: they stay on the NFS server across a reboot,
# and /tmp is never cleaned by a mount).
#
#   nix-build machines/esp32s31-coreboard1/netroot-default.nix -A netroot
#   result/bin/populate-netroot <dir>            # as a normal user, no root needed; then copy <dir> to the
#                                               # export of the NFS server (README.md)
#
# The kernel mounts the root (root=/dev/nfs, nfsroot= and ip= are in the Image, kernel-ncm), so the
# file system below only says what it is, for the generated mount list: the init skips a mount point
# that already is one.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  bp = pkgs.buildPackages;
  toplevel = config.system.build.toplevel;
  closure = bp.closureInfo { rootPaths = [ toplevel ]; };

  populate = bp.writeShellScriptBin "populate-netroot" ''
    set -eu
    export PATH=${bp.coreutils}/bin:${bp.findutils}/bin
    if [ $# -ne 1 ] || [ "$1" = -h ] || [ "$1" = --help ]; then
      echo "usage: populate-netroot DIR   (the NFS export of the board, e.g. /srv/s31)" >&2
      exit 2
    fi
    dir=$1
    mkdir -p "$dir/nix/store" "$dir/sbin" "$dir/etc" "$dir/var" "$dir/tmp" "$dir/root" \
      "$dir/proc" "$dir/sys" "$dir/dev" "$dir/run" "$dir/home"
    chmod 1777 "$dir/tmp"
    # read-only store paths of an earlier run must be writable to be replaced
    chmod -R u+w "$dir/nix/store"
    # Copy the closure. Everything is owned by you; the board mounts the export with root
    # (no_root_squash) and does not care about the owner. README.md copies the tree to the export
    # as root-owned (tar --owner=0). No account of the board has uid 1000 (see the assertion in
    # netroot.nix). Old store paths are never removed: when the
    # tree grows, rm -rf the directory and run this again.
    n=$(wc -l < ${closure}/store-paths)
    echo "populate-netroot: $n store paths into $dir/nix/store"
    xargs -a ${closure}/store-paths cp -a --no-preserve=ownership -f -t "$dir/nix/store"
    ln -sfn ${toplevel}/init "$dir/sbin/init"
    echo "populate-netroot: done, /sbin/init -> ${toplevel}/init"
  '';

  netroot = bp.runCommand "esp32s31-netroot" { } ''
    mkdir -p $out/bin
    ln -s ${populate}/bin/populate-netroot $out/bin/populate-netroot
    ln -s ${toplevel} $out/toplevel
  '';
in
{
  # The root of the kernel, mounted before the init runs (fstab of the NFS root is not needed).
  fileSystems = lib.mkForce {
    "/" = {
      device = "10.31.0.1:/srv/s31";
      # not "nfs": that would add nfs-utils and rpcbind to the system, the kernel does the mount
      fsType = "auto";
      options = [ "rw" ];
    };
  };

  # No slots, no update, no data partition: one system, in /srv/s31 of the NFS server.
  busyboxInit.update.enable = lib.mkForce false;
  busyboxInit.earlyCommands = lib.mkForce "";
  # usb0 is configured by the kernel (ip= of the command line): udhcpc would fight it.
  busyboxInit.dhcp.interfaces = lib.mkForce [ ];

  # Only matters when a normal user fills the export directly: the files then appear on the board
  # owned by that uid (normally 1000), and an account with that uid would own the system. With a
  # root-owned export it is harmless. The `nixos` user is off here (root has the console shell), and
  # nothing else may take 1000.
  users.users.nixos.enable = lib.mkForce false;
  assertions = [
    {
      assertion = lib.all (u: !u.enable || u.uid != 1000) (lib.attrValues config.users.users);
      message = "netroot: no user of the board may have uid 1000 (the owner of the files if a normal user populates the export)";
    }
  ];

  system.build.netroot = netroot;
}
