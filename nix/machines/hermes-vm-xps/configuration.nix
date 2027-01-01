{ config, lib, pkgs, ... }:
{
  imports = [
    ../_common/base/default.nix
    ../_common/monitoring.nix
    ../_common/nix-deploy-user.nix
    ../_common/qemu-vm-guest.nix
    ../_common/tailscale-client.nix
    ./services/hermes-agent.nix
    ./services/hermes-backup-source.nix
    ./services/hermes-alert-mail.nix
  ];

  # A failed podman-hermes start is silent otherwise: the unit sits inactive and
  # only a human noticing gets it restarted (2026-12-31: the gateway was down
  # 1h46m after a reboot before anyone looked). Watch the container unit via the
  # shared failure-mail machinery; the gateway's :8644 API probe on k3s only
  # covers the server, not the unit that owns it.
  #
  # OnFailure fires only on the *failed* state, and two silent modes never
  # reach it: a skipped start job (the 2026-12-31 `inactive (dead)`; also what
  # a failed hermes-profile-env-sync/hermes-model-pin does via requires=), and
  # a crash loop (RestartSec=10s keeps restarts outside systemd's default
  # start-limit window, so the unit sits `activating (auto-restart)` forever).
  # The two required units are watched directly (they do fail); the
  # podman-hermes-alive probe below covers both silent modes -- it fails while
  # the gateway is not active, and a clean run clears the outage marker.
  rueb.failureMail = {
    enable = true;
    sendmailCmd = "${pkgs.msmtp}/bin/msmtp --from=root@rueb.dev";
    units = [
      "podman-hermes.service"
      "podman-hermes-alive.service"
      "hermes-profile-env-sync.service"
      "hermes-model-pin.service"
    ];
  };

  # Freshness probe: proof the gateway is up, not just that its last start job
  # succeeded (docs/alerting.md: "freshness must be a proof of run"). The 30s
  # recheck gives restarts in flight (nixos-rebuild, restartUnits) a grace so
  # planned deploys do not mail.
  systemd.services.podman-hermes-alive = {
    description = "Fail while podman-hermes is not active";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = pkgs.writeShellScript "podman-hermes-alive" ''
        set -uo pipefail
        state="$(${pkgs.systemd}/bin/systemctl show podman-hermes -p ActiveState --value)"
        if [ "$state" != "active" ]; then
          sleep 30
          state="$(${pkgs.systemd}/bin/systemctl show podman-hermes -p ActiveState --value)"
        fi
        if [ "$state" != "active" ]; then
          echo "FAIL: podman-hermes is $state"
          exit 1
        fi
        echo "OK: podman-hermes active"
      '';
    };
  };

  systemd.timers.podman-hermes-alive = {
    description = "Check podman-hermes is active every five minutes";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "5m";
      OnUnitActiveSec = "5m";
      Unit = "podman-hermes-alive.service";
    };
  };

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  # Disk layout (disko)
  disko.memSize = 8192;
  disko.imageBuilder.imageFormat = "qcow2";
  disko.devices.disk.main = {
    device = "/dev/vda";
    imageName = "hermes-vm-xps";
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
    hostName = "hermes-vm-xps";
    # Tailnet access is gated by headscale ACLs, not nftables.
    firewall.extraInputRules = ''
      iifname tailscale0 accept
    '';
  };

  users.users.rramirez = {
    isNormalUser = true;
    uid = 1000;
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = [ "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAkQS5ohCDizq24WfDgP/dEOonD/0WfrI0EAZFCyS0Ea" ];
  };
  security.sudo.wheelNeedsPassword = false;

  # Inbound SSH identity for the Hermes agent container, so it can administer
  # the VM it runs on (see ./services/hermes-agent.nix).
  #
  # BLAST RADIUS: this account has NOPASSWD sudo, so the private key is root on
  # this machine. That is deliberate -- Hermes is meant to manage this VM -- but
  # it is why the key is its own account rather than `rramirez`: a human wheel
  # identity must not accumulate machine credentials, and revoking Hermes must
  # not mean rotating me. The container runs as root with `--network=host`, so
  # treat any compromise of the agent as compromise of this host.
  #
  # Key location: /opt/data/.ssh inside the container (host:
  # /var/lib/hermes/.ssh), bind-mounted over /root/.ssh so the agent's `~/.ssh`
  # resolves to it. It is NOT in the container overlay, so it survives rebuilds.
  # Note the private half is therefore also rsynced into the homeserver backup by
  # ./services/hermes-backup-source.nix -- acceptable trade for durability, but
  # it means the backup set holds a root credential for this VM.
  # Fingerprint: SHA256:fPgn0UKPdZycuvYk6+vNQhASKCA8DOnNuZDWPFBMfaA
  # Rotate by regenerating the pair in /var/lib/hermes/.ssh and redeploying.
  users.users.hermes = {
    isSystemUser = true;
    group = "hermes";
    shell = pkgs.bashNonInteractive;
    home = "/var/lib/hermes-ssh";
    createHome = true;
    openssh.authorizedKeys.keys = [
      ''no-agent-forwarding,no-X11-forwarding ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKfXUJXc+A6ZuRLS2x2hMFAKs5jxIxUOLazasZ6GFOJu hermes-container@hermes-vm-xps''
    ];
  };

  users.groups.hermes = { };

  # Full machine management. `sudo` works without a tty (NixOS does not set
  # requiretty), so the authorized_keys restrictions above do not block it.
  security.sudo.extraRules = [{
    users = [ "hermes" ];
    commands = [{
      command = "ALL";
      options = [ "NOPASSWD" ];
    }];
  }];

  system.stateVersion = "25.11";
}
