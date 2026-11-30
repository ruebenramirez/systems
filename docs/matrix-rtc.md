# MatrixRTC (Element Call)

Voice and video calls on `matrix.rueb.dev` run on a self-hosted LiveKit stack on
`ssdnodes-1`, next to the homeserver. Media is E2E-encrypted end to end: the SFU
forwards frames it cannot read.

Config lives in
[`nix/machines/ssdnodes-1/srv/matrix-rtc.nix`](../nix/machines/ssdnodes-1/srv/matrix-rtc.nix),
with the homeserver's half — the `matrix_rtc.foci` list — in
[`srv/matrix.nix`](../nix/machines/ssdnodes-1/srv/matrix.nix).

## Topology

```
                      ┌─ SNI www.microsoft.com ─> sing-box Reality :8443
clients ── TCP/443 ── HAProxy ─┬─ SNI turn.rueb.dev ─> LiveKit TURN/TLS 127.0.0.1:5349
                      └─ else ─> nginx 127.0.0.1:8444 (PROXY protocol)
                                   ├─ matrix.rueb.dev      ─> continuwuity :6167
                                   ├─ matrix-rtc.rueb.dev  ─> lk-jwt-service 127.0.0.1:8080
                                   │      /get_token /sfu/get /healthz
                                   │      └─ verifies the OpenID token against matrix.rueb.dev
                                   │         and mints a LiveKit JWT
                                   └─ matrix-rtc.rueb.dev  ─> livekit 127.0.0.1:7880
                                          /rtc (WS signalling), /

clients ── UDP/50000-51000 ─────────────> LiveKit WebRTC media (node_ip 172.93.51.14)
clients ── TCP/7881 ────────────────────> LiveKit ICE/TCP fallback
clients ── UDP/3479 ────────────────────> LiveKit TURN/UDP
clients ── TCP/443 (SNI turn.rueb.dev) ─> LiveKit TURN/TLS, via HAProxy above
```

Continuwuity publishes the transport through MSC4143:
`/_matrix/client/v1/rtc/transports` and
`org.matrix.msc4143.rtc_foci` in `/.well-known/matrix/client`, both pointing at
`https://matrix-rtc.rueb.dev`. Element Call reads that, asks
`/sfu/get` for a JWT and SFU URL, then connects to `wss://matrix-rtc.rueb.dev`.

## Ports

| Port | Proto | Where | What |
|------|-------|-------|------|
| 7880 | tcp | loopback only | LiveKit HTTP + `/rtc` websocket |
| 7881 | tcp | public | ICE/TCP fallback when UDP is unusable |
| 50000-51000 | udp | public | WebRTC media |
| 3479 | udp | public | TURN/UDP |
| 5349 | tcp | not firewalled-open | TURN/TLS, reached as `turn.rueb.dev:443`; LiveKit binds it on all addresses, so the firewall is what keeps it loopback-only |
| 8080 | tcp | loopback only | lk-jwt-service |

`services.livekit.openFirewall` is left off on purpose: it would also open 7880,
which would let a client bypass nginx. The public ports are listed in
[`srv/firewall.nix`](../nix/machines/ssdnodes-1/srv/firewall.nix) instead.

**TURN/UDP is on 3479, not the conventional 3478.** `derp.rueb.dev` runs on this
same box and `services.tailscale.derper` binds STUN on 3478 (its
`stunPort` default, advertised to every tailnet client by headscale). LiveKit
advertises whatever port it listens on, so clients follow it to 3479 without
configuration; networks that block UDP are served by TURN/TLS on 443.

## Certificates

`matrix-rtc.rueb.dev` is an ordinary nginx vhost: HTTP-01, HAProxy-fronted on
loopback `:8444`, same listen stanza as `matrix.rueb.dev`.

`turn.rueb.dev` exists only to be issued. nginx answers its HTTP-01 challenge
and returns 404 to everything else, because HAProxy routes its TLS straight to
LiveKit — LiveKit terminates TURN/TLS itself and always advertises
`turns:turn.rueb.dev:443`.

`livekit.service` runs `DynamicUser=yes`, so it cannot be given a group that may
read the 0640 ACME key (the trick `srv/sing-box.nix` uses for Hysteria2 does not
work for a unit with no fixed uid). The cert and key are passed as extra
`LoadCredential` entries instead, which systemd stages from root, and
`security.acme.certs."turn.rueb.dev".reloadServices` restarts LiveKit after a
renewal because it reads the files once at startup.

Both names, plus the two renewal units, are in failure-mail coverage via
[`srv/alerting.nix`](../nix/machines/ssdnodes-1/srv/alerting.nix).

## Rotating the LiveKit key pair

The key pair is one line, `<keyname>: <secret>`, in a single file in
`systems-secrets` that **both** services consume:

```
secrets/livekit-server-ssdnodes-1.yaml   # one entry: lk-jwt-service: <secret>
```

Generate a pair, rekey the file for the ssdnodes-1 host key, bump the
`systems-secrets` input, and deploy:

```bash
nix run nixpkgs#livekit -- generate-keys   # prints key name + secret
# edit the sops file in systems-secrets, commit, then:
nup-fleet --upgrade ssdnodes-1
```

`restartUnits` on the secret restarts both services when the value changes, so
the two never disagree. A rotation invalidates issued JWTs immediately; live
calls keep their existing peer connections and reconnect on the next join.

## Module quirks worth knowing

- **`services.lk-jwt-service.keyFile` takes exactly one `key: secret` line.**
  The nixpkgs module passes the file straight through as `LIVEKIT_KEY_FILE`, and
  the broker parses a single pair. Extra settings go through
  `systemd.services.lk-jwt-service.environment` — that is how
  `LIVEKIT_FULL_ACCESS_HOMESERVERS=matrix.rueb.dev` is set, and why the loopback
  bind is a `lib.mkForce` over the module's `:8080`.
- **`LIVEKIT_URL` is echoed to clients.** The broker returns it as the SFU URL,
  so it must be the public `wss://matrix-rtc.rueb.dev`, not loopback — even
  though the broker also dials that same URL for its own API calls.
- **The broker reaches the homeserver over the public URL.** It dials the
  server name inside the OpenID token (`matrix.rueb.dev`), so the JWT path
  hairpins through HAProxy and nginx. `LIVEKIT_CS_API_URL_OVERRIDES` exists if
  that ever needs pinning to loopback.
- **Both packages come from `nixpkgs-unstable`.** 26.05 pins livekit 1.11.0 (no
  `turn.proxy_protocol`) and lk-jwt-service 0.4.4 (pre-0.7 full-access
  semantics, old key-file format).
- **PROXY protocol is required on the TURN/TLS path.** HAProxy dials LiveKit
  from loopback; without `send-proxy-v2` + `turn.proxy_protocol = true`, TURN
  reports `127.0.0.1` as the XOR-MAPPED-ADDRESS and Firefox abandons the
  allocation.

## Verifying a call

```bash
curl -sS https://matrix-rtc.rueb.dev/healthz   # 200 from lk-jwt-service
curl -sS https://matrix-rtc.rueb.dev/         # OK from LiveKit
systemctl status livekit lk-jwt-service
journalctl -u livekit -b | grep nodeIP        # nodeIP=172.93.51.14
```

Then two accounts on different networks — one on the LAN, one on phone LTE, so
the public ICE path is actually exercised. `chrome://webrtc-internals` shows
which candidate pair won; a `relay` pair is proof TURN was used.
<https://livekit.com/webrtc/connection-test> pointed at
`wss://matrix-rtc.rueb.dev` is a quicker media sanity check.
