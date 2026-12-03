{ config, lib, pkgs, ... }:
{
  imports = [
    ../_common/base/default.nix
    ../_common/monitoring.nix
    ../_common/nix-deploy-user.nix
    ../_common/qemu-vm-guest.nix
    ../_common/container-mirrors.nix
    ../_common/dev.nix
    ../_common/tailscale-client.nix
    ../_common/rust-dev.nix
    ../_common/services/kubernetes.nix
    ../_common/vm-nfs-client.nix
    # Offload all builds to fwai0; no local compilation.
    ./remote-builder-fwai0.nix
  ];

  # Boot configuration
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;
  # Enable IP forwarding (required for routing features)
  boot.kernel.sysctl = {
    "net.ipv4.ip_forward" = 1;
    "net.ipv6.conf.all.forwarding" = 1;
  };

  # Disk layout (disko)
  disko.memSize = 8192;
  disko.imageBuilder.imageFormat = "qcow2";
  disko.devices.disk.main = {
    device = "/dev/vda";
    imageName = "dev-vm-xps";
    imageSize = "200G";
    type = "disk";
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          type = "EF00";
          size = "512M";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };
        root = {
          size = "100%";
          content = {
            type = "filesystem";
            format = "ext4";
            mountpoint = "/";
          };
        };
      };
    };
  };

  networking = {
    hostName = "dev-vm-xps";
  };

  # data share from homeserver tank -> /mnt/data
  my.vmNfsClient.mounts.data = { };

  networking.firewall.allowedTCPPorts = [
    1313 # hugo blog dev
    5173
    8000
  ];

  # Rootless podman, which needs no group for rramirez: a normal user gets a
  # subuid range automatically. `dockerCompat` keeps the `docker` command as an
  # alias so old habits and copy-pasted snippets still work.
  virtualisation.podman = {
    enable = true;
    dockerCompat = true;
  };

  my.containerMirrors.enable = true;

  users.users.rramirez = {
    isNormalUser = true;
    uid = 1000;
    extraGroups = [ "audio" "networkmanager" "sound" "wheel" ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAkQS5ohCDizq24WfDgP/dEOonD/0WfrI0EAZFCyS0Ea"
      # Kenny, the hermes Ops agent on hermes-vm-xps. Pinned to that host's
      # tailnet address, so a leaked copy cannot authenticate from anywhere else;
      # the private half is sops secret `kenny-ops-ssh-key` on hermes-vm-xps.
      # Still grants wheel, so it is root-equivalent on this host.
      "from=\"100.64.0.14\" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFat3VdQVy3GW4udKpQ0Lc7VyULnRpxnHGeVJr+ejlEn"
    ];
  };
  security.sudo.wheelNeedsPassword = false;

  system.stateVersion = "25.11";
}
