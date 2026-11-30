{ modulesPath, ... }:
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
  ];

  boot.kernelParams = [
    "net.ifnames=0"
    "console=ttyS0,115200n8"
    "console=tty1"
    # QEMU/KVM here has no guest CET support (upstream series still unmerged),
    # but `-cpu host` still advertises user_shstk, so glibc enables shadow
    # stack and processes segfault at `ret` after a syscall. Disable it.
    "nousershstk"
  ];

  networking = {
    useNetworkd = true;
    useDHCP = false;
    interfaces.eth0.useDHCP = true;
    # Transitional: the running guest still uses enp1s0 until it reboots into
    # net.ifnames=0. Remove once all guests are running as eth0 (Phase 5b).
    interfaces.enp1s0.useDHCP = true;
    nftables.enable = true;
    firewall.checkReversePath = "loose";
  };

  systemd.services."serial-getty@ttyS0" = {
    enable = true;
    wantedBy = [ "multi-user.target" ];
  };

  services.qemuGuest.enable = true;
  services.spice-vdagentd.enable = true;

  # Let `nixos-rebuild --target-host` push unsigned closures to minimal guests
  # that don't import the full base profile.
  nix.settings.trusted-users = [ "rramirez" ];

  # Growing a VM's disk after the fact is two independent NixOS knobs, and a
  # guest needs both: `boot.growPartition` adds growpart.service (partition),
  # `autoResize` adds the x-systemd.growfs mount option (filesystem). With only
  # the first, a grown disk boots with a grown partition and a small filesystem.
  boot.growPartition = true;
  fileSystems."/".autoResize = true;

  # Incus guest agent: enables `incus exec`, file push and disk automount for VMs.
  virtualisation.incus.agent.enable = true;
}
