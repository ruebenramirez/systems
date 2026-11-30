{ config, lib, pkgs-unstable, secretFile, ... }:

let
  # The SFU and the JWT broker share one public origin: Element Call POSTs
  # <livekit_service_url>/sfu/get, so both have to live under one host name.
  rtcHost = "matrix-rtc.rueb.dev";
  homeserver = "matrix.rueb.dev";

  # TURN gets its own name because LiveKit advertises `turns:<domain>:443` and
  # nothing else can own that SNI on this box.
  turnHost = "turn.rueb.dev";

  # ssdnodes-1's static public address, advertised verbatim as the server ICE
  # candidate. Keep in sync with networking.interfaces.enp3s0.
  publicIPv4 = "172.93.51.14";

  livekitPort = 7880;
  livekitIceTcpPort = 7881;
  jwtPort = 8080;
  # derper already holds UDP/3478 for tailnet STUN
  # (services.tailscale.derper.stunPort), so LiveKit's TURN/UDP listener sits one
  # port over. LiveKit advertises the port it binds, so clients follow it there.
  turnUdpPort = 3479;
  # HAProxy forwards turn.rueb.dev:443 here; LiveKit always advertises 443.
  turnTlsPort = 5349;

  turnCertDir = config.security.acme.certs.${turnHost}.directory;
in
{
  # MatrixRTC (Element Call) backend: LiveKit forwards encrypted media,
  # lk-jwt-service trades a Matrix OpenID token for a LiveKit JWT, and
  # Continuwuity advertises both over MSC4143 (see ./matrix.nix).
  #
  # Ingress mirrors the homeserver: HAProxy :443 (SNI) -> nginx 127.0.0.1:8444
  # (PROXY protocol) -> livekit and lk-jwt-service on loopback. TURN/TLS is the
  # one exception: HAProxy passes it through unencrypted so LiveKit terminates it.

  sops.secrets.livekit-key = secretFile "livekit-server-ssdnodes-1" // {
    restartUnits = [ "livekit.service" "lk-jwt-service.service" ];
  };

  services.livekit = {
    enable = true;
    # 26.05 pins 1.11.0, which has neither turn.proxy_protocol nor current TURN
    # code.
    package = pkgs-unstable.livekit;
    keyFile = config.sops.secrets.livekit-key.path;
    # The module's openFirewall would also open the HTTP port, letting clients
    # walk around the reverse proxy; ./firewall.nix opens what is actually public.
    openFirewall = false;
    settings = {
      bind_addresses = [ "127.0.0.1" "::1" ];
      port = livekitPort;
      rtc = {
        tcp_port = livekitIceTcpPort;
        port_range_start = 50000;
        port_range_end = 51000;
        # The public address is configured on enp3s0 itself, so there is nothing
        # for STUN discovery to find; node_ip is what gets advertised.
        use_external_ip = false;
        node_ip = publicIPv4;
      };
      # Rooms come from lk-jwt-service, never from an unauthenticated join.
      room.auto_create = false;
      turn = {
        enabled = true;
        domain = turnHost;
        udp_port = turnUdpPort;
        tls_port = turnTlsPort;
        # HAProxy dials this listener from loopback. Without the PROXY header
        # TURN answers XOR-MAPPED-ADDRESS with 127.0.0.1, and Firefox drops the
        # allocation outright.
        proxy_protocol = true;
        cert_file = "/run/credentials/livekit.service/turn-cert";
        key_file = "/run/credentials/livekit.service/turn-key";
      };
    };
  };

  services.lk-jwt-service = {
    enable = true;
    # 26.05 pins 0.4.4, which predates the 0.7 full-access semantics and still
    # expects the old key-file format.
    package = pkgs-unstable.lk-jwt-service;
    # Echoed back to clients as the SFU URL, so this has to be the public origin
    # and not the loopback one the broker could also have used.
    livekitUrl = "wss://${rtcHost}";
    keyFile = config.sops.secrets.livekit-key.path;
    port = jwtPort;
  };

  systemd.services.lk-jwt-service = {
    after = [ "sops-nix.service" ];
    environment = {
      # Refuses to start without this; it is what grants full room access to
      # callers whose OpenID token names this homeserver.
      LIVEKIT_FULL_ACCESS_HOMESERVERS = homeserver;
      # The module binds every interface and leaves it to the firewall. Loopback
      # behind nginx costs nothing and removes the question.
      LIVEKIT_JWT_BIND = lib.mkForce "127.0.0.1:${toString jwtPort}";
    };
  };

  # livekit.service is DynamicUser=, so it cannot be handed a group that may read
  # the 0640 ACME key the way sing-box is. systemd reads both files as root and
  # drops them into the unit's credential directory instead.
  systemd.services.livekit = {
    after = [ "sops-nix.service" "acme-${turnHost}.service" ];
    wants = [ "sops-nix.service" "acme-${turnHost}.service" ];
    serviceConfig.LoadCredential = [
      "turn-cert:${turnCertDir}/fullchain.pem"
      "turn-key:${turnCertDir}/key.pem"
    ];
  };

  services.nginx.virtualHosts.${rtcHost} = {
    enableACME = true; # HTTP-01 via nginx :80 (grey-cloud DNS)
    addSSL = true;
    listen = [
      { addr = "0.0.0.0"; port = 80; }
      { addr = "[::0]"; port = 80; }
      { addr = "127.0.0.1"; port = 8444; ssl = true; proxyProtocol = true; }
      { addr = "[::1]"; port = 8444; ssl = true; proxyProtocol = true; }
    ];

    # A regex beats the `/" prefix, so the broker keeps its own paths and LiveKit
    # keeps /rtc for signalling.
    locations."~ ^/(get_token|sfu/get|healthz)$" = {
      proxyPass = "http://127.0.0.1:${toString jwtPort}";
      extraConfig = ''
        proxy_buffering off;
      '';
    };

    locations."/" = {
      proxyPass = "http://127.0.0.1:${toString livekitPort}";
      proxyWebsockets = true;
      extraConfig = ''
        proxy_buffering off;
        proxy_read_timeout 3600s;
      '';
    };
  };

  # Issuance only: HAProxy routes turn.rueb.dev TLS to LiveKit, so nginx never
  # serves this name beyond answering HTTP-01 for it.
  services.nginx.virtualHosts.${turnHost} = {
    enableACME = true;
    addSSL = true;
    listen = [
      { addr = "0.0.0.0"; port = 80; }
      { addr = "[::0]"; port = 80; }
      { addr = "127.0.0.1"; port = 8444; ssl = true; proxyProtocol = true; }
      { addr = "[::1]"; port = 8444; ssl = true; proxyProtocol = true; }
    ];
    locations."/".return = "404";
  };

  # LiveKit reads the TURN certificate once, at startup.
  security.acme.certs.${turnHost}.reloadServices = [ "livekit.service" ];
}
