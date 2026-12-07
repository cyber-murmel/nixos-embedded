{ config, pkgs, lib, modulesPath, ... }:

with lib;
{
  imports = [
    (modulesPath + "/profiles/headless.nix")
    (modulesPath + "/profiles/perlless.nix")
  ];

  environment = {
    defaultPackages = lib.mkForce [];
    # busybox provides the shell and the usual tools (ls, cp, ip, wget, vi, ...);
    # systemd provides systemctl, journalctl and updatectl.
    systemPackages = lib.mkForce (
      lib.optional (!(config.busyboxInit.enable or false)) config.systemd.package
      ++ [ (lib.lowPrio pkgs.busybox) ] # systemd's reboot/poweroff/... win
    );
  };

  documentation = {
    info.enable = mkDefault false;
    man.enable = mkDefault false;
    nixos.enable = mkDefault false;
  };

  programs.command-not-found.enable = mkDefault false;

  # The firewall needs iptables, which is not part of the image.
  networking.firewall.enable = mkDefault false;

  security = {
    polkit.enable = mkDefault false;
    audit.enable = mkDefault false;
  };

  services.udisks2.enable = mkDefault false;
  services.lvm.enable = mkDefault false;
  boot.bcache.enable = mkDefault false;
  programs.fuse.enable = mkDefault false;
  fonts.fontconfig.enable = mkDefault false;

  # Boards that need firmware blobs list them in hardware.firmware.
  hardware.enableRedistributableFirmware = mkDefault false;

  boot = {
    enableContainers = mkDefault false;
    # Without the default initrd modules (SATA, USB storage, dm_mod, ...), which
    # trimmed kernels lack and would fail the initrd build on, only the SD/eMMC
    # block driver is listed. Boards add their host controller driver to
    # boot.initrd.availableKernelModules; other NixOS modules (file systems) may
    # add theirs as well.
    initrd.includeDefaultModules = mkDefault false;
    initrd.availableKernelModules = [ "mmc_block" ];
    # None of the boards has a TPM; this also keeps tpm-tis and tpm-crb out of
    # the initrd, which trimmed kernels do not provide.
    initrd.systemd.tpm2.enable = mkDefault false;
  };
  # This isn't perfect, but let's expect the user specifies an UTF-8 defaultLocale
  i18n.supportedLocales = [ (config.i18n.defaultLocale + "/UTF-8") ];

  # The headless profile disables the ttyS0 getty, but the serial console is the
  # only console on most of these boards (bpi-r4-pro debug UART).
  systemd.services."serial-getty@ttyS0".enable = lib.mkForce true;

  # The Out Of Memory daemon is not worth its size on small boards.
  systemd.oomd.enable = mkDefault false;

  disabledModules = [ "profiles/all-hardware.nix" ];
}
