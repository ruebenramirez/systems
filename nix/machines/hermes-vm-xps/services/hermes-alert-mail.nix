{ pkgs, tailnet, ... }:
# msmtp for failure-mail: alert mail is submitted to Stalwart's internal listener
# (port 2525) on homeserver over the tailnet. That listener is unauthenticated
# fleet mail exempt from SPF/spam checks (port 25 is not), and Stalwart rejects
# a bare EHLO hostname, hence `domain`. Same shape as
# forgejo-ci-runner-vm/services/ci-alert-mail.nix and ssdnodes-1/srv/alerting.nix.
{
  environment.systemPackages = [ pkgs.msmtp ];

  environment.etc."msmtprc" = {
    mode = "0644";
    text = ''
      defaults
      tls off
      from root@rueb.dev
      domain mail.rueb.dev

      account stalwart
      host ${tailnet.host "homeserver"}
      port 2525

      account default : stalwart
    '';
  };

  # The transport crosses the tailnet, but failure-mail@ orders only after
  # network-online.target: a boot-time alert racing tailscaled is lost with no
  # retry. homeserver's msmtp is loopback, so only this host needs the ordering.
  systemd.services."failure-mail@".after = [ "tailscaled.service" ];
}
