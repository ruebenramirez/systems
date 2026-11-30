{ config, pkgs, ... }:

{

  # List services that you want to enable:
  # Open ports in the firewall.
  # networking.firewall.allowedTCPPorts = [ ... ];
  # networking.firewall.allowedUDPPorts = [ ... ];
  networking.firewall.allowedTCPPorts = [
    80
    443
    7881 # LiveKit ICE/TCP fallback; the SFU's HTTP port stays loopback-only
  ];
  networking.firewall.allowedUDPPorts = [
    443  # sing-box Hysteria2
    3479 # LiveKit TURN/UDP (3478 belongs to derper's STUN)
  ];
  # LiveKit WebRTC media, sized well past what a family server can fill.
  networking.firewall.allowedUDPPortRanges = [
    { from = 50000; to = 51000; }
  ];
  # Or disable the firewall altogether.
  # networking.firewall.enable = false;
}

