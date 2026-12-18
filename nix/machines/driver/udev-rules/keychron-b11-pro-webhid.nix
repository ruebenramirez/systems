{ config, pkgs, ... }:
{
  # Keychron B11 Pro - allow WebHID access, wired USB only.
  # Keychron's Launcher is a wired-USB tool (the 2.4GHz dongle can appear
  # in the picker but refuses; Bluetooth is not a Launcher transport), so
  # no BT hidraw rules: untested and unsupported upstream.
  # GROUP, not just uaccess: logind applies no uaccess ACLs on driver, so
  # uaccess alone leaves the nodes root-only (see docs/keychron-launcher-webhid.md).
  services.udev.extraRules = ''
    KERNEL=="hidraw*", SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3434", ATTRS{idProduct}=="07b0", GROUP="keychron", MODE="0660", TAG+="uaccess"
  '';

  # Scoped group, not `input`: input membership is read access to every
  # keyboard on the box.
  users.groups.keychron = { };
  users.users.rramirez.extraGroups = [ "keychron" ];
}
