{ pkgs, pkgs-unstable, ... }:

let
  # From pkgs-unstable on purpose. 26.05 pins fluffychat 2.6.0 (May 2026), which
  # predates FluffyChat's move to MatrixRTC: it has no LiveKit/MSC4143 code at
  # all, so a 26.05 web build cannot use the calling stack this fleet runs
  # (issue #150), and its 1:1 calls were broken on web anyway (upstream #3518,
  # fixed August 2026). This is the generation the phones run.
  fluffychatPackage = pkgs-unstable.fluffychat-web;

  # FluffyChat reads config.json from the web root at runtime (only for
  # settings the browser has not already stored), so these need no rebuild --
  # unlike Element's build-time conf.
  fluffychatConfig = pkgs.writeTextFile {
    name = "fluffychat-config.json";
    destination = "/config.json";
    text = builtins.toJSON {
      # Preselects matrix.rueb.dev in the sign-in page's server field.
      #
      # presetHomeserver is left alone: it skips the intro page straight into a
      # login flow, which is a UX call and not a correctness one. It used to
      # hard-crash homeservers with no OIDC/SSO provider -- ours -- with
      # "GoException: no routes for location: /login" (upstream #3603, fixed
      # 2026-09-12), so it is safe to try now, but nothing here needs it.
      defaultHomeserver = "https://matrix.rueb.dev";
    };
  };

  # The web target's $out *is* the bundle root (index.html at the top level),
  # so the config only has to be merged in beside it.
  fluffychatWeb = pkgs.symlinkJoin {
    name = "fluffychat-web";
    paths = [
      fluffychatPackage
      fluffychatConfig
    ];
  };
in
{
  # FluffyChat is static files; the client talks to matrix.rueb.dev (ssdnodes-1)
  # directly -- the homeserver sends CORS headers, so no /_matrix proxy here.
  users.users.nginx.extraGroups = [ "ruebdev-wildcard-tls" ];

  services.nginx = {
    enable = true;
    virtualHosts."chat.rueb.dev" = {
      forceSSL = true;
      useACMEHost = "rueb.dev";
      root = fluffychatWeb;

      locations."/" = {
        # SPA: unknown paths fall back to index.html.
        tryFiles = "$uri $uri/ /index.html =404";
      };

      # Reload-visible config, never a stale cached copy. FluffyChat fetches it
      # relative to the page, and the page is always served at /.
      locations."= /config.json" = {
        extraConfig = ''add_header Cache-Control "no-store";'';
      };

      # A stale cached index pins an old hashed bundle after a rebuild.
      locations."= /index.html" = {
        extraConfig = ''add_header Cache-Control "no-store";'';
      };

      # Fixed-name, not content-hashed: this is what pins the entrypoint and the
      # service worker version, so caching it survives a rebuild.
      locations."= /flutter_bootstrap.js" = {
        extraConfig = ''add_header Cache-Control "no-store";'';
      };

      # FluffyChat ships a self-unregistering service worker; keep it uncached so
      # no browser keeps an old registration (and its cached bundle) alive.
      locations."= /flutter_service_worker.js" = {
        extraConfig = ''add_header Cache-Control "no-store";'';
      };
    };
  };
}
