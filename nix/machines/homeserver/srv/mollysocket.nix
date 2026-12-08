{ config, secretFile, ... }:

{
  # MollySocket: Signal -> UnifiedPush bridge so Molly gets push instead of
  # polling (issue #147). Tailnet-only by construction: nginx
  # defaultListenAddresses pins every vhost to 100.64.0.1 and
  # mollysocket.rueb.dev must stay a DNS-only (grey-cloud) record pointing at
  # that tailnet IP -- a proxied or public A record silently exposes the
  # pairing UI. The firewall allows 443 on every interface, so the vhost's own
  # tailnet-only allow/deny is the backstop for the day that binding or the
  # grey-cloud record slips -- see the location below.

  # The linked-device credentials live in mollysocket.db, which systemd puts at
  # /var/lib/private/mollysocket: StateDirectory is redirected under the private
  # dir for DynamicUser services. A recovery-key change = Signal account
  # takeover. It sits on zroot/local/root, which no off-host backup path
  # replicates: syncoid ships tank/data only and hosted-sites-backup pulls
  # ssdnodes-1's /srv. Never add zroot or /var/lib to a plaintext backup or
  # replication source.

  services.mollysocket = {
    enable = true;

    # VAPID private key and allowed_uuids arrive via EnvironmentFile: systemd
    # reads it as root before the DynamicUser drops privileges, so the file stays
    # 0400 root. Never put either in `settings` -- the module renders settings to
    # a world-readable nix-store path, and this repo is mirrored publicly.
    environmentFile = config.sops.secrets.mollysocket-env.path;

    settings = {
      host = "127.0.0.1";
      port = 8020;
      # Locked down at first deploy; the module default ["*"] is an open relay.
      # This is the SSRF guard, not a preference: mollysocket refuses any push URL
      # whose host is not listed. The phone's distributor hands out
      # up.conversations.im endpoints, not the up.cheogram.com #147 assumed.
      allowed_endpoints = [ "https://up.conversations.im" ];
      # webserver stays on at its default. Molly re-registers its UnifiedPush
      # endpoint on its own schedule, so the register route has to answer; with
      # it off every re-registration fails and a rotated endpoint strands push
      # silently. Reach is restricted at the vhost instead.
      # allowed_uuids is deliberately absent: the allow-list identifies a person,
      # and `settings` lands world-readable in the nix store of a publicly
      # mirrored repo. It ships as MOLLY_ALLOWED_UUIDS in the environmentFile
      # above, which figment merges over this file -- setting it here too would
      # be silently overridden. A new device is an edit to that secret.
      # Form matters: ["<uuid>"]. A bare string is a config parse error and the
      # process exits instead of starting.
    };
  };

  # secrets/mollysocket-server-homeserver.yaml in systems-secrets. The
  # `-server-homeserver` suffix is load-bearing: it is what matches the
  # `.+-homeserver\.yaml` rule in .sops.yaml, and there is no catch-all rule,
  # so any other name fails closed with no recipients at all.
  # The file must exist in systems-secrets before the first switch:
  # sops-install-secrets.service fails without it and activation aborts
  # (order: secret -> build -> deploy).
  # sops-nix defaults the key to the secret name, so the file holds:
  #   mollysocket-env: |
  #     MOLLY_VAPID_PRIVKEY=<output of `mollysocket vapid gen`>
  #     MOLLY_ALLOWED_UUIDS=["<uuid>"]
  # restartUnits is required: the unit embeds only the secret path, so a
  # rotated key changes no derivation and systemd would never re-run it.
  sops.secrets.mollysocket-env = secretFile "mollysocket-server-homeserver" // {
    mode = "0400";
    restartUnits = [ "mollysocket.service" ];
  };

  # nginx must read the *.rueb.dev wildcard cert owned by the shared group.
  users.users.nginx.extraGroups = [ "ruebdev-wildcard-tls" ];

  services.nginx = {
    enable = true;
    virtualHosts."mollysocket.rueb.dev" = {
      # onlySSL, not forceSSL: homeserver's tailnet firewall allows 443 and not
      # 80, so a redirect block is unreachable dead config. onlySSL gives this
      # vhost the single 443 listener and no cleartext one.
      onlySSL = true;
      useACMEHost = "rueb.dev";
      # Belt to the listener's braces. Routable reach is headscale-policy.hujson's
      # call, but this deny-all keeps the pairing UI unreachable from the public
      # internet if defaultListenAddresses or the grey-cloud record ever slips.
      # The whole headscale v4 pool, not one node: pairing is a two-device flow
      # (the QR page opens on whichever machine is handy, the phone scans it) and
      # headscale reallocates addresses on re-registration, so a /32 here
      # silently strands pairing -- nginx 403s and the phone just reports a
      # failed registration. mollysocket still refuses any link whose account is
      # not in MOLLY_ALLOWED_UUIDS.
      locations."/" = {
        proxyPass = "http://127.0.0.1:8020";
        recommendedProxySettings = true;
        extraConfig = ''
          allow 100.64.0.0/10;
          deny all;
        '';
      };
    };
  };
}
