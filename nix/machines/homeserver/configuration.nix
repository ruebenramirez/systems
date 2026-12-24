{ config, pkgs, ... }:

{
  imports = [
    ../_common/base/default.nix
    ../_common/monitoring.nix
    ../_common/nix-deploy-user.nix
    ../_common/gpu-amd.nix
    ../_common/home-vpn-client.nix
    ../_common/tailscale-client.nix
    ../_common/services/kubernetes.nix
    ../_common/services/login-shell-anchor/default.nix
    ../_common/services/zpool-rescue/default.nix
    ./hardware-configuration.nix

    # virtualization services
    ../_common/services/virtualization-amd.nix
    ../_common/services/vm-storage.nix
    ../_common/services/vm-nfs-server.nix

    # homeserver services
    ./srv/acme-wildcard.nix
    ./srv/alerting.nix
    ./srv/audiobookshelf.nix
    ./srv/firewall.nix
    ./srv/fluffychat-web.nix
    ./srv/forgejo.nix
    ./srv/freshrss.nix
    ./srv/headscale-server.nix
    ./srv/hermes-backup.nix
    ./srv/hosted-sites-backup.nix
    ./srv/immich.nix
    ./srv/jellyfin.nix
    ./srv/mail-sync.nix
    ./srv/matrix-backup.nix
    ./srv/mollysocket.nix
    ./srv/nginx.nix
    ./srv/podman-only.nix
    ./srv/postgresql.nix
    ./srv/redis.nix
    ./srv/smb-shares.nix
    ./srv/searx.nix
    ./srv/stalwart.nix
    ./srv/webmail.nix

  ];

  # Use the systemd-boot EFI boot loader.
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  networking = {
    hostName = "homeserver";
    # Generate a random hostId: `openssl rand -hex 4`
    hostId = "cf24992e";

    nftables.enable = true;
    networkmanager.enable = true;
  };

  # Users
  users.users.rramirez = {
    isNormalUser = true;
    uid = 1000;
    extraGroups = [ "adbusers" "audio" "networkmanager" "sound" "wheel" "ydotool" ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAkQS5ohCDizq24WfDgP/dEOonD/0WfrI0EAZFCyS0Ea"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIJ1wxfdli9d8p0rCgry6QD5AfhU75q5uRtiqfFG2mlu"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOgBVnhpFWDK0G7+ylfGqUUq8n2G5zc47QOaf3CSd2lP"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICLEy9lNT6rOmwOgSZjbE3GGZyDubPd6IAEZqwlnIZY8"
      # syncoid
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAoT6LnPxojekkdEDX5MxA9hpiSOK1RX95h41aK1wkX7"
    ];
  };
  security.sudo.extraRules = [{
    users = [ "rramirez" ];
    commands = [{
      command = "ALL";
      options = [ "NOPASSWD" ];
    }];
  }];

  networking.firewall.allowedTCPPorts = [ 1313 ];

  # ZFS
  services.zfs = {
    autoScrub = {
      enable = true;
      interval = "weekly";
    };
    autoSnapshot = {
      enable = true;
      monthly = 3;
    };
  };
  systemd.services.zfs-scrub.unitConfig.ConditionACPower = true;

  # The 2026-11-19 outage: every tank vdev hangs off one daisy-chained USB hub,
  # that hub dropped for ~3 seconds, and ZFS left the pool suspended for 19 hours
  # because nothing re-tried. zpool clear alone recovers that failure mode, so
  # usbResetDevices stays empty -- toggling hub authorization needs a sysfs name
  # like "6-1" that is not stable across enumeration changes, so verify it on the
  # host before opting in.
  rueb.zpoolRescue = {
    enable = true;
    pools = [ "tank" ];
    probeDir = "/tank";
  };

  # The other half of that outage: ~/.config/fish and ~/bin were symlinks into
  # /tank/Shares/rueb/code, so fish blocked reading them and SSH hung after the
  # last-login banner -- on a host that was up, with sshd running. The checkout
  # moves to zroot; every other repo in the share keeps its current path.
  rueb.loginShellAnchor = {
    enable = true;
    poolRoots = [ "/tank" ];
    anchorDir = "/home/rramirez/code";
    poolDir = "/tank/Shares/rueb/code";
  };

  services.sanoid = {
    enable = true;
    interval = "daily";
    datasets."tank/data" = {
      recursive = false;
      autosnap = true;
      autoprune = true;
      hourly = 0;
      daily = 7; # keeps 7 daily backups
      weekly = 2; # keeps 4 weekly backups
      monthly = 0; # keeps 2 monthly backups
      yearly = 0;
    };
  };

  environment.systemPackages = with pkgs; [ sanoid ];

  # NFS shares for VM guests, backed by the tank zpool:
  #   /tank/vm-nfs-shares/<host>/<mount>
  my.vmNfsServer = {
    enable = true;
    shares."dev-vm-xps" = [ "data" ];
    # k3s dynamic PVCs (my.k3sNfsPvc): every claim becomes a subdirectory of
    # `pvc`, so the tank's existing sanoid/syncoid coverage is what protects
    # cluster data. `pvc` is the export the CSI driver is configured with.
    shares."k3s-cluster" = [ "pvc" ];
    # the x220's standalone dev cluster (my.k3sNfsPvc on that host); separate
    # from k3s-cluster/pvc so the clusters never share a volume namespace
    shares."x220" = [ "pvc" ];
  };

  system.stateVersion = "25.05";
}
