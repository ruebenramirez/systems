{ config, pkgs, secretFile, tailnet, ... }:

{
  imports =
    [
      ../_common/base/default.nix
      ../_common/nix-deploy-user.nix
      ../_common/desktop/default.nix
      ../_common/tailscale-client.nix
      ../_common/services/k3s-nfs-pvc.nix
      ../_common/desktop/razer-keyboard.nix
      ./hardware-configuration.nix
    ];

  # Use the systemd-boot EFI boot loader.
  boot.loader.systemd-boot.enable = true;

  # Limit the number of generations kept in /boot to prevent partition exhaustion
  boot.loader.systemd-boot.configurationLimit = 10;

  boot.loader.efi.canTouchEfiVariables = true;

  networking = {
    hostName = "x220";
    hostId = "6f612d27";
    networkmanager.enable = false;

    wireless = {
      enable = true;
      enableHardening = false;
      extraConfigFiles = [
        "/persist/etc/wpa_supplicant.conf"
      ];
      extraConfig = ''
        ctrl_interface=DIR=/run/wpa_supplicant GROUP=wheel
        update_config=1
      '';
      userControlled = true;
      interfaces = [ "wlp3s0" ];
    };
    useNetworkd = true;
    useDHCP = false;
  };
  systemd.network.networks = {
    # Wi-Fi Interface
    "30-wireless" = {
      matchConfig.Name = "wlp3s0";
      networkConfig.DHCP = "yes";
    };
    # Built-in 1G Ethernet
    "40-ethernet-built-in" = {
      matchConfig.Name = "enp0s25";
      networkConfig.DHCP = "yes";
    };
  };

  systemd.network.wait-online = {
    enable = true;
    anyInterface = true;
    timeout = 30;
  };

  # Define a user account. Don't forget to set a password with 'passwd'.
  users.users.rramirez = {
    isNormalUser = true;
    uid = 1000;
    extraGroups = [
      "audio"
      "network"
      "openrazer"
      "video"
      "wheel"
      "ydotool"
    ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAkQS5ohCDizq24WfDgP/dEOonD/0WfrI0EAZFCyS0Ea"
    ];
  };
  security.sudo.extraRules = [
    {
      users = ["rramirez"];
      commands = [
        {
          command = "ALL";
          options = ["NOPASSWD"];
        }
      ];
    }
  ];

  # Standalone single-node dev cluster -- deliberately separate from the fleet
  # k3s cluster (k3s-1/2/3): no shared token, CA, or join path.
  sops.secrets.k3s-cluster-token = secretFile "k3s-server-x220" // {
    # k3s reads the token as root; nothing else needs it.
    mode = "0400";
  };

  # PVCs ride the homeserver tank over NFS, same convention as the fleet
  # cluster but its own share so the two clusters never touch each other's
  # volumes. LAN-pinned by design: the dev cluster's storage exists at home.
  my.k3sNfsPvc.share = "/x220/pvc";

  services.k3s = {
    enable = true;
    role = "server";
    clusterInit = true;
    tokenFile = config.sops.secrets.k3s-cluster-token.path;
    # local-path would silently win over the NFS StorageClass for bare PVCs.
    disable = [ "local-storage" ];
    extraFlags = [
      # kubectl over the tailnet has to verify the serving cert, which only
      # names the node name/IP, `kubernetes`, and localhost by default.
      "--tls-san"
      (tailnet.host config.networking.hostName)
    ];
  };

  # the CSI driver calls mount.nfs on the node
  boot.supportedFilesystems = [ "nfs" ];

  # k3s assumes these; without them flannel/Kube-proxy silently fail to route.
  boot.kernelModules = [ "br_netfilter" "overlay" "nf_conntrack" ];
  boot.kernel.sysctl = {
    "net.ipv4.ip_forward" = 1;
    "net.ipv6.conf.all.forwarding" = 1;
    "net.bridge.bridge-nf-call-iptables" = 1;
    "net.bridge.bridge-nf-call-ip6tables" = 1;
  };

  # The API server is reachable from the tailnet only; the cluster token is the
  # authentication boundary. LAN access would expose 6443 on whatever network
  # the laptop roams into -- add it here if that ever matters.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 6443 ];

  environment.systemPackages = [ pkgs.kubectl ];
  environment.variables.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
  environment.shellAliases.k = "k3s kubectl";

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

  # laptop power management
  powerManagement.enable = true;
  services.tlp = {
    enable = true;
    settings = {
      # # disable boost to save external usb-c pd battery bank power
      # CPU_BOOST_ON_AC = 0;
      # CPU_BOOST_ON_BAT = 0;

      # Optimize for battery while on AC.
      #   (run laptop frequently on external battery packs)
      CPU_SCALING_GOVERNOR_ON_AC = "powersave";
      CPU_ENERGY_PERF_POLICY_ON_AC = "power";

      # Optimize for battery runtime while on battery.
      CPU_SCALING_GOVERNOR_ON_BAT = "powersave";
      CPU_ENERGY_PERF_POLICY_ON_BAT = "power";

      # # extend the life of the battery (I'm always plugged in anyways)
      # START_CHARGE_THRESH_BAT0 = 40; # 40 and bellow it starts to charge
      # STOP_CHARGE_THRESH_BAT0 = 80; # 80 and above it stops charging
    };
    # Validate status: `sudo tlp-stat -b`
  };

  # if laptop lid closes. Plain suspend: no swap device, so hibernate can't work.
  services.logind.settings.Login.HandleLidSwitch = "suspend";
  # # clamshell w/out power
  # services.logind.settings.Login.HandleLidSwitch = "ignore";
  # # clamshell w/ power
  # services.logind.settings.Login.HandleLidSwitchDocked = "ignore";

  services.cron = {
    enable = true;
    # Clean up nixOS generations
    # NOTE: Still requires a nix-rebuild switch to update grub
    # List generations: nix-env --list-generations -p /nix/var/nix/profiles/system
    systemCronJobs = [
      "0 1 * * * root nix-env --delete-generations +10 -p /nix/var/nix/profiles/system 2>&1 | logger -t generations-cleanup"
    ];
  };

  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. It's perfectly fine and recommended to leave
  # this value at the release version of the first install of this system.
  # Before changing this value read the documentation for this option
  # (e.g. man configuration.nix or on https://nixos.org/nixos/options.html).
  system.stateVersion = "24.05"; # Did you read the comment?
}
