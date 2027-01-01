{ pkgs, ... }:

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
{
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
}
