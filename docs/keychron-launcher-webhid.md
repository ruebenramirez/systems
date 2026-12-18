# Keychron Launcher (WebHID) on `driver`

Keychron's [Launcher](https://launcher.keychron.com) is a web app that
remaps keys and flashes firmware by talking to the keyboard **directly
over WebHID** — no local daemon. On Linux that means the browser opens
`/dev/hidrawN` for the keyboard **read-write**, and the kernel only lets
it if the browser's user has rw on that node. Everything below follows
from that one sentence.

## How it is supposed to work

1. Chromium-based browser only (Chrome, Chromium, ungoogled-chromium,
   Brave, Edge). Firefox does not implement WebHID.
2. The keyboard enumerates several `hidraw` nodes (kbd, mouse, system
   interface). The Launcher lists them all; only some answer the
   control protocol, so "listed" ≠ "will connect".
3. Keychron's own guidance: use a **wired USB** connection for
   Launcher/firmware work. A 2.4 GHz dongle can appear in the picker
   but refuse the connection; Bluetooth is not a Launcher transport.
4. The browser needs rw on the node. Upstream's answer is a udev rule
   with `TAG+="uaccess"`, which asks systemd-logind to ACL the node to
   the active seat user.

## What is different on `driver`

`driver` does not actually use logind uaccess ACLs. Observed live:

- `/dev/input/event*` and `/dev/hidraw*` carry **no** `user:` ACL
  entries; they are group-`input` `0660`, and the user is not in
  `input`.
- sway nevertheless holds those nodes open — the ACLs existed when sway
  opened them at session start and were gone later; an open fd survives
  ACL removal, so the compositor hides the fact that nothing has ACLs
  anymore.
- `/dev/uinput` *does* have a manually-set ACL, so ACLs work on this
  host; logind is simply not applying `uaccess` to new devices.

This is a known trap, not a local quirk: community Keychron udev repos
say outright that a rule with `TAG+="uaccess"` alone does nothing on
such hosts — the guides that "work" also set `MODE=` or a `GROUP=` the
user belongs to.

## Symptom when it goes wrong

The device appears in the Launcher's connect picker, and connecting
fails. `chrome://device-log/` is the diagnostic:

```
HIDEvent[...] Failed to open '/dev/hidraw4': FILE_ERROR_ACCESS_DENIED
HIDEvent[...] Access denied opening device read-write, trying read-only.
```

## Diagnosing

```sh
# which hidraw nodes belong to the keyboard
grep HID_NAME /sys/class/hidraw/hidraw*/device/uevent
# what the browser's user actually has on that node
getfacl -p /dev/hidraw4
udevadm info -q property /dev/hidraw4 | grep -E 'ID_(VENDOR|MODEL)=|TAGS'
```

`TAGS=:uaccess:seat:` with no `user:` ACL line means exactly the
situation above: the rule fired, logind did not.

## Current state on `driver`

- The rules from PR #230
  (`nix/machines/driver/udev-rules/keychron-b11-pro-webhid.nix`) match
  the B11 Pro over wired/dongle (`idVendor 3434`) only, and set
  `GROUP="keychron", MODE="0660", TAG+="uaccess"`. WebHID over BT is
  deliberately not covered: Keychron's Launcher is a wired-USB tool and
  the BT path was untested.
- Before the group existed, a manual `sudo setfacl -m u:1000:rw
  /dev/hidraw4` made the Launcher connect — confirming the diagnosis —
  but **setfacl on a device node is ephemeral**: it is lost on replug
  and on reboot.

## The fix: a scoped group

Stop relying on logind on this host and grant a scoped group, same
pattern as every other group-based device rule:

```nix
users.groups.keychron = { };
users.users.rramirez.extraGroups = [ "keychron" ];

# on the wired/dongle rule:
KERNEL=="hidraw*", SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3434", ATTRS{idProduct}=="07b0", \
  GROUP="keychron", MODE="0660", TAG+="uaccess"
```

A dedicated `keychron` group rather than `input`: membership in `input`
is read access to every keyboard on the box — a keylogger grant — to
solve a permissions problem for one device. Keep `TAG+="uaccess"` so
the rule stays correct on hosts where logind does work.

## References

- <https://github.com/ryanmusante/keychron-udev> — states the
  `uaccess`-alone caveat plainly.
- <https://gist.github.com/rinaldo-rex/37740390f7049bfe77ae0171851b9ca1> —
  same "listed but fails to open" symptom and fix.
- <https://issues.chromium.org/issues/445971850> — Chromium's push for
  logind `TakeDevice()` arbitration instead of blanket uaccess.
