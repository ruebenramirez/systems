# Fleet keys — inventory, rotation, revocation

Every SSH key and credential the fleet trusts, what it can do, and how to turn
it over. Read this before rotating anything.

## Why this document exists

Several of these keys are `trusted-users` on the Nix daemon, and one has
NOPASSWD sudo on every machine. A leaked key here is not an inconvenience, it
is root. The blast radius column is the only thing that makes the inventory
useful, so it is filled in from live state, not from intent.

Two of them deliberately live **outside sops**, because their private half has to
be usable by something that cannot decrypt sops (an agent container, a bare
replication target). Those are the ones to look at hardest: they are not covered
by `scripts/check-sops-secrets.sh` and nothing fails loudly if they drift.

## Inventory

| Key | Private half lives in | Trusted by | Privilege | Blast radius if leaked |
|---|---|---|---|---|
| `forgejo_runner_ssh_key` | sops secret, `systems-secrets/secrets/nixdeploy-client-forgejo-ci-runner-vm.yaml` **only** | `nixdeploy` on **all 14 hosts** | nix `trusted-user` + **NOPASSWD sudo ALL** | **Total fleet compromise.** This is the crown jewel; nothing else comes close. |
| `fwai0_builder_ssh_key` | sops secret, `systems-secrets/secrets/nix-builder-client-dev-vm-xps.yaml` | `nixbuilder` on **fwai0 only** | nix `trusted-user`, **no sudo**, no interactive shell | Can queue builds on fwai0 and import store paths. Cannot read user data, activate configs, or reach any other host. |
| `tailscale-auth-key` | one sops file per host (`headscale-client-<host>.yaml`); one value per host, all distinct | headscale (`homeserver`) | Can join a *new* node to the tailnet as that host | One node, one host, expiring. Rogue tailnet node; lateral pivot risk but not direct root. Rotate that host's key. |
| sops age key (`~/.ssh/id_ed25519.age`) | admin workstation only, **not in the repo**; backup copy in 1Password | every file's recipient list | Decrypts every host's secrets | All secrets at once. Guard this one like the deploy key. |
| syncoid replication key | **not in sops** — `/persist/secrets/syncoid-replication/id_ed25519_nop` on `pi-syncoid-target`, owned by user `syncoid` | `rramirez@homeserver` authorized_keys | ZFS read of `tank/data` | Backup data disclosure. Note it is a *no-passphrase* key sitting outside sops management. |
| `hermes` container key | **not in sops** — `/var/lib/hermes/.ssh/id_ed25519` on `hermes-vm-xps` (bind-mounted into the container as `~/.ssh`). Also copied into the homeserver backup by `hermes-backup-source.nix`. | `hermes` on **hermes-vm-xps only** | **NOPASSWD sudo ALL** on that VM | Root on `hermes-vm-xps`. The agent runs as uid 10000 with `--network=host`, and this is the key it reads as its own `~/.ssh/id_ed25519` — which holds NOPASSWD sudo ALL on that VM — so a compromised agent already holds it, and the backup set now holds it too. |
| `kenny_ops_ssh_key` (`kenny-ops-ssh-key`) | sops secret, `systems-secrets/secrets/kenny-client-hermes-vm-xps.yaml`, rendered to `/run/secrets` on `hermes-vm-xps` and bind-mounted read-only into the container at `/opt/data/.ssh/id_ed25519_dev-vm-xps`, which is the agent's real `~/.ssh` (uid 10000, `HOME=/opt/data`) | `rramirez` on **dev-vm-xps only** | **NOPASSWD sudo ALL** on that VM, but `from="100.64.0.14"` pins it to `hermes-vm-xps`'s tailnet address | Root on `dev-vm-xps`, and only reachable from `hermes-vm-xps`: a copy taken off that host cannot authenticate. Never on persistent disk, so it is not in the homeserver backup the way the hermes container key is. |
| host SSH keys | `/persist/etc/ssh/` on each host | peers' `known_hosts` | Server identity | Trust corruption; see `docs/host-addressing.md` for the pinned pins. |

> **Unverified claim in this table:** the `no interactive shell` column for
> `nixbuilder` (and the same `shell = pkgs.bashNonInteractive` used by
> `nixdeploy` and `hermes`) does not appear to hold. On `hermes-vm-xps`, all
> three resolve in `/etc/passwd` to `/run/current-system/sw/bin/bash`, which
> symlinks to `bash-interactive-5.3p9` — an interactive shell. The store path
> for `bashNonInteractive` is present in the closure but is not what the account
> gets. Treat "no interactive shell" as intent, not live state, until re-checked.

## Rotation procedures

The generic steps (bump the flake lock, deploy, roll back) are in
[Secrets: Applying a change to a machine](secrets.md#applying-a-change-to-a-machine).
Below is only what is specific to each key.

### `forgejo_runner_ssh_key` (fleet deploy key)

Order matters — the new key must be trusted everywhere before the old one stops
working, or CI cannot deploy the fix that installs the new key.

1. Generate: `ssh-keygen -t ed25519 -N '' -C "forgejo-ci-runner-vm fleet deploy key" -f /tmp/new_deploy_key`
2. Update the public half in `nix/machines/_common/nix-deploy-user.nix`
   (`deployPubKey`).
3. Deploy **every host** so all of them trust the new key: `nup-fleet` (all
   machines). Do not skip any — the key is trusted on all of them.
4. Replace the private half in `systems-secrets/secrets/nixdeploy-client-forgejo-ci-runner-vm.yaml`,
   commit, push, bump the `systems` flake lock, redeploy `forgejo-ci-runner-vm`.
5. Verify from the runner that the new key authenticates, then revoke the old
   key by redeploying (the `authorizedKeys` list is declarative, so the old key
   disappears on the next activation of each host).

### `fwai0_builder_ssh_key`

1. Generate a fresh ed25519 pair.
2. Update `builderPubKey` in `nix/machines/fwai0/services/nix-builder-access.nix`.
3. Deploy `fwai0`.
4. Replace the secret in `systems-secrets/secrets/nix-builder-client-dev-vm-xps.yaml`,
   push, bump the lock, deploy `dev-vm-xps`.
5. Verify the offload: on `dev-vm-xps`, an uncached unsigned `.drv` must print
   `building '...' on 'ssh-ng://nixbuilder@fwai0.tailnet.rueb.dev'`.

### `hermes` container key (`hermes-vm-xps`)

Deliberately **not in sops**: the private half has to be usable by the Hermes
agent container, which has no sops access, and `/var/lib/hermes` is the only
durable path in it (VM root disks are not backed up — see
`docs/incus-vm-management.md`). The trade is that the same directory is rsynced
into the homeserver backup, so the backup set holds a root credential for this
VM. To keep the key rebuildable-instead-of-backed-up instead, add
`--exclude '.ssh'` to the rsync in `nix/machines/hermes-vm-xps/services/hermes-backup-source.nix`.

1. Generate in place on the VM. The directory is bind-mounted into the container
   as `~/.ssh`, so writing it here is what the agent picks up:

   ```sh
   ssh hermes-vm-xps
   sudo install -d -m 0700 -o 10000 -g 10000 /var/lib/hermes/.ssh
   sudo ssh-keygen -t ed25519 -N '' -C hermes-container@hermes-vm-xps \
     -f /var/lib/hermes/.ssh/id_ed25519
   sudo chown 10000:10000 /var/lib/hermes/.ssh/id_ed25519*
   ```

   Never build this key in a Nix derivation: anything in the store is readable
   on the build host (`fwai0`) and is copied to the target in the clear.

2. Update the pubkey and the fingerprint comment in
   `nix/machines/hermes-vm-xps/configuration.nix`
   (`users.users.hermes.openssh.authorizedKeys.keys`).
3. `nup-fleet hermes-vm-xps`.
4. Verify from inside the container:

   ```sh
   sudo podman exec hermes ssh -o BatchMode=yes \
     hermes@hermes-vm-xps.tailnet.rueb.dev 'sudo -n id'
   ```

   Expect `uid=0(root)`.

The container's `HOME` is `/root`, so `~/.ssh` only resolves to this key because
`hermes-agent.nix` bind-mounts `/var/lib/hermes/.ssh` over `/root/.ssh`. If that
mount is ever dropped the agent silently goes back to writing keys into the
overlay, and they are destroyed on the next rebuild — which looks exactly like a
bad key.

### `kenny_ops_ssh_key` (Kenny → dev-vm-xps)

Kenny is the Ops Hermes profile on `hermes-vm-xps`; this is his key into
`dev-vm-xps`. Unlike the hermes container key it **is** in sops, because the
host can decrypt it and hand it to the container, which keeps it off the
persistent disk and out of the homeserver backup set.

Known deviation from the hermes-vm-xps principle that a machine credential should
not sit on a human wheel identity: this one authorises `rramirez`, not a
dedicated account. Accepted deliberately — Kenny needs the human's dev
environment as it is — but it means revoking Kenny is a key rotation and not a
disabled account, and `rramirez` on `dev-vm-xps` now has two credentials that
grant it root.

1. Generate: `ssh-keygen -t ed25519 -N '' -C kenny-ops-agent@hermes-vm-xps -f /tmp/kenny_key`
2. Update the public half in `nix/machines/dev-vm-xps/configuration.nix`
   (`users.users.rramirez.openssh.authorizedKeys.keys`) — keep the
   `from="100.64.0.14"` prefix, and update it if headscale ever reallocates
   `hermes-vm-xps`'s address (`getent hosts hermes-vm-xps.tailnet.rueb.dev`).
3. Re-encrypt `systems-secrets/secrets/kenny-client-hermes-vm-xps.yaml` with the
   new private half under the same `kenny-ops-ssh-key` key, push, bump the
   `systems` flake lock on `systems-secrets`, then deploy **both** hosts —
   `hermes-vm-xps` to place the new private half, `dev-vm-xps` to trust the new
   public half. Order matters: deploy the secret holder first or Kenny loses
   access mid-rotation.
4. Verify **as uid 10000**, not as root:

   ```sh
   sudo podman exec --user 10000 hermes ssh -o BatchMode=yes \
     -i /opt/data/.ssh/id_ed25519_dev-vm-xps \
     rramirez@dev-vm-xps.tailnet.rueb.dev 'sudo -n id'
   ```

   Plain `podman exec hermes` lands as the image's default user, root, and root
   can read almost anything — so it passes even when the agent itself cannot. The
   first cut of this mount pointed at `/root/.ssh`, which is 0700 and untraversable
   by uid 10000, and a root-mode test waved it through.

A rotation does not reach a running container on its own: the bind mount holds the
inode it resolved at container creation, so once sops re-renders the file the
mount points at a deleted inode (`//deleted` in `/proc/self/mountinfo`, link count
0) still serving the old key. `restartUnits = [ "podman-hermes.service" ]` on the
secret closes this: sops-install-secrets collects the restart units of changed
secrets and runs `systemctl --no-block try-restart` (pinned sops-nix d797e27,
`pkgs/sops-install-secrets/main.go`), and the podman unit recreates the container
on every start (`podman rm -f` in the pre-start script, `podman run --replace`),
so the bind re-resolves to the new inode. Rotation does reach the running
container this way.

One-time cleanup on deploy: the #189 deploy left a root-owned 0-byte placeholder
at `/var/lib/hermes/.ssh/id_ed25519_dev-vm-xps` (podman fabricates one for a
missing bind source; the new `requires` on `sops-install-secrets.service`
prevents new ones). It stays visible in the container at `/root/.ssh/` via the
`/var/lib/hermes/.ssh:/root/.ssh` bind, where a root-mode `ssh -i` fails on it
with "invalid format" — delete it once after deploying.

The `from=` pin is the only thing containing this key, so treat a dropped
`from=` in a diff as a privilege escalation, not a formatting change.

### Editing sops files

`sops` in nixpkgs (3.13.3) has no working edit subcommand — verified:
`sops rm f.yaml k` fails with a misleading *"no matching creation rules found"*
even when a rule matches, and `sops set f.yaml k v` fails with *"Invalid set index
format"*. Do not hand-edit the YAML either: the MAC covers the whole tree, so
deleting a key by text edit makes the file undecryptable.

The working procedure is decrypt → modify → re-encrypt **in place at the file's
real path**, so `.sops.yaml` picks the recipients for that path:

```bash
export SOPS_AGE_KEY_FILE=~/.ssh/id_ed25519.age
sops -d secrets/<file>.yaml > /tmp/<file>.yaml      # edit /tmp/<file>.yaml
cp /tmp/<file>.yaml secrets/<file>.yaml
sops -e -i secrets/<file>.yaml
```

The trap that bites: `sops -e plain.yaml > secrets/<file>.yaml` chooses the
creation rule from the **input** path, so it encrypts to the wrong recipients and
reports success.

Two more: block scalars are re-indented on re-encrypt, and sops takes the format
from the file extension, so writing to a non-`.yaml` name silently produces JSON.

Always verify after: the file decrypts, the intended key is gone or added, every
*other* value is byte-identical, and `sops updatekeys -y` says
`already up to date` while leaving the tree clean.

## Emergency revocation

If a key is compromised and you cannot rotate cleanly:

1. **Deploy key compromised:** remove `nixdeploy`'s `authorizedKeys` (or the whole
   `nix-deploy-user` import) and deploy. Because that needs the same channel CI
   uses, do it from a workstation with the sops age key, not from CI.
2. **Builder key compromised:** drop `nixbuilder`'s key from
   `nix-builder-access.nix`, deploy `fwai0`. Nothing else is affected — that is
   the point of the split.
3. **Hermes container key compromised:** drop the key from
   `users.users.hermes.openssh.authorizedKeys.keys` in
   `nix/machines/hermes-vm-xps/configuration.nix` and deploy `hermes-vm-xps`.
   This closes only the SSH path. The agent runs as uid 10000 in the host
   network namespace, and its own `~/.ssh/id_ed25519` holds NOPASSWD sudo ALL
   on this VM, so if the agent itself is what got popped, assume the VM is
   gone — re-stage it rather than cleaning it.
4. **Workstation / age key compromised:** this is a revocation, not a re-encrypt,
   and it takes three ordered steps (see
   [`systems-secrets/CONVENTIONS.md`](https://code.rueb.dev/rueb/systems-secrets/src/branch/main/CONVENTIONS.md)):
   remove the key from `.sops.yaml`; `sops updatekeys` **then**
   `sops rotate --in-place` on every affected file, in that order; only then
   rotate the credentials themselves. `updatekeys` alone re-wraps the same data
   key, so a party that could read the file before can still read it after — and
   every historical revision in git remains decryptable with the old key. Assume
   every SSH key listed above was readable, since all of them were.
5. After any revocation, run `scripts/check-sops-secrets.sh`.

## headscale pre-auth keys

Each host holds its own non-reusable pre-auth key (`headscale-client-<host>.yaml`,
headscale ids 16–25, minted with `-e 8760h`, all expiring **2027-10-26**).
The set grows as hosts are added: `x220`'s key (id 29) was minted at its
re-enrollment on 2026-12-22 and expires **2027-12-21**.

Mint (on `homeserver`):

```sh
sudo headscale preauthkeys create -u 1 -e 8760h -o json
```

**Capture the `id` from that output.** It is the only reliable handle for the key
later: `headscale preauthkeys list` masks the key value
(`hskey-auth-XXXX***********`), so a created key can never be matched to a
`list` row by value. Every ten hosts once shared one reusable key with a
~156-year expiry, which made any single leak equivalent to unlimited permanent
node enrollment as `rueb`.

Revoke: `sudo headscale preauthkeys expire --id <n>` (or `delete`). Rotating the
sops value without revoking in headscale changes nothing about what headscale
accepts. Expiring is not the same as proving — verify capability, e.g. start a
throwaway `tailscaled` with its own state file and `--tun=userspace-networking`
(so it cannot disturb the live tunnel) and confirm the old key is refused.

A running host never re-reads its key: `tailscaled-autoconnect` runs
`tailscale up --auth-key` only in `NeedsLogin` / `NeedsMachineAuth` / `Stopped`, so
rotation cannot break an enrolled host — and node keys are independent of pre-auth
keys, so expiring one never displaces a live node.

Two rules earned the hard way during the October 2026 rotation:

1. Never drive a destroy loop from a comparison whose failure mode is silent
   non-matching. A loop that expired "everything that didn't match a host key"
   expired all ten host keys, because masking made every comparison fail.
   Assert that something matched before destroying anything.
2. `tailscale up` echoes the auth key in its error output. Redact anything that
   captures a failed re-auth.

### Auditing the key set

`scripts/check-headscale-keys.sh` cross-references `preauthkeys list` and
`nodes list` against the stored sops keys and reports:

- keys that are reusable or expire beyond `MAX_EXPIRY_DAYS` (default 820)
  without a recorded exception — the id-2 shape from rueb/systems#34;
- stored host keys that match no headscale key (expired, deleted, or wrong),
  and headscale keys that match no host (orphans);
- hosts whose key user differs from their node user — re-enrollment would
  move the node to a different user and change its ACLs, the
  `download-vm-xps` finding from rueb/systems#34.

Matching uses the unmasked `hskey-auth-<prefix>` half that `list` reveals;
full key values are never printed and never leave sops. Run it after every
mint or revocation. A deliberate exception (e.g. a per-device reusable key)
goes in the `EXCEPTIONS` map at the top of the script **and** in this
document — the map entry is the code, this document is the reason.

## Rotation ground rules

Standing rules, from the October 2026 fleet rotation:

1. **Research before rotate.** For each credential, record what it is (format,
   issuer, scope), how the dependent service consumes it (path, env var,
   `LoadCredential`, one-shot vs long-lived, cached in a database?), what rotation
   breaks and in what order, and how to verify success without waiting for a
   scheduled job. No rotation runs before that is written down.
2. **Recent rotation is not a skip condition.**
3. **Rotate the pair, not the half.** Where a public half is committed here, both
   halves land in the same change.
4. **Never hand-edit a sops file** — see above.

## Pending rotation

`forgejo_secrets_token` (the runner's read-only Forgejo token for this private
repo) was left unrotated in the October 2026 pass. It is scoped with more than
read access to `systems-secrets`; rotating it means generating a new token in
Forgejo, updating `secrets/forgejo-client-forgejo-ci-runner-vm.yaml`, and
redeploying `forgejo-ci-runner-vm`.

It is live as of 2026-11-05, when it was offered to both private repos by hand and
accepted. The nightly failure in `rueb/notes` #866 that same night was *not* this
token: the failing fetch never presented a credential at all. Rotating it is
scheduled maintenance, not a fix to reach for during an incident.

## Credentials with no declarative home

Outside sops, outside this repo's reach, and therefore invisible to
`check-sops-secrets.sh` — each is a rotation that has to be remembered by hand:

| Where | What | Status |
|---|---|---|
| `pi-syncoid-target:/persist/secrets/syncoid-replication/id_ed25519_nop` | no-passphrase ZFS replication key | documented gap; move into sops |
| `ssdnodes-1` WordPress containers (`:8011`, `:8012`) | `wp-config.php` DB password + auth salts | no declarative home at all |
| headscale SQLite (`/var/lib/headscale`) | node keys, pre-auth key set | rotate via the `headscale` CLI, not sops |
| `openrouter-client-homeserver.yaml` | OpenRouter key for the removed OpenWebUI | orphaned by #98: revoke the key in the OpenRouter dashboard, then delete the file from systems-secrets |

The last row is a different failure mode from the rest: the credential is
encrypted with the right recipients, but no `sops.secrets` entry reads it, so no
host ever decrypts it. With OpenWebUI gone there is no consumer left, but the
key itself is live at the provider — deleting the sops file only removes the
repo's copy. Revoke it in the OpenRouter dashboard first, then delete the file
from systems-secrets.

## See also

- [`docs/secrets.md`](secrets.md) — how a secret reaches a host, how changes are
  applied and rolled back, and the CI check that gates them.
- [`systems-secrets/CONVENTIONS.md`](https://code.rueb.dev/rueb/systems-secrets/src/branch/main/CONVENTIONS.md)
  — recipient model and the revocation procedure.
