{ config, pkgs, ... }:

let
  # USB keyboards that take over from the built-in ThinkPad keyboard while plugged in.
  # productMatch is the ENV{PRODUCT} form udev reports on remove: vendor/product, no leading zeros.
  externalKeyboards = [
    {
      name = "Lofree Flow84";
      vendor = "05ac";
      product = "024f";
      productMatch = "5ac/24f";
    }
    {
      name = "Razer Huntsman V2 Tenkeyless";
      vendor = "1532";
      product = "026b";
      productMatch = "1532/26b";
    }
  ];

  takeoverIds = builtins.concatStringsSep "|" (map (k: "${k.vendor}:${k.product}") externalKeyboards);

  laptopKeyboard = "1:1:AT_Translated_Set_2_keyboard";

  # One script for add and remove: it reads what is actually plugged in and derives
  # the laptop keyboard state, so unplugging one of several keyboards is safe.
  toggleKbd = pkgs.writeShellScript "toggle-thinkpad-kbd" ''
    SWAY_PID=$(${pkgs.procps}/bin/pgrep -u 1000 -x sway)
    if [ -z "$SWAY_PID" ]; then
      echo "$(date): Sway not running, skipping toggle." >> /tmp/kbd-toggle.log
      exit 0
    fi
    export SWAYSOCK="/run/user/1000/sway-ipc.1000.$SWAY_PID.sock"

    connected=""
    for idfile in /sys/bus/usb/devices/*/idVendor; do
      [ -f "$idfile" ] || continue
      dir="''${idfile%/idVendor}"
      id="$(${pkgs.coreutils}/bin/cat "$idfile"):$(${pkgs.coreutils}/bin/cat "$dir/idProduct")"
      case "$id" in
        ${takeoverIds}) connected="$connected $id" ;;
      esac
    done

    if [ -n "$connected" ]; then
      ${pkgs.sway}/bin/swaymsg input "${laptopKeyboard}" events disabled
      echo "$(date): Thinkpad keyboard disabled - external keyboard connected:$connected" >> /tmp/kbd-toggle.log
    else
      ${pkgs.sway}/bin/swaymsg input "${laptopKeyboard}" events enabled
      echo "$(date): Thinkpad keyboard enabled - no external keyboard connected" >> /tmp/kbd-toggle.log
    fi
  '';

  udevRules = builtins.concatStringsSep "\n" (map (k: ''
    ACTION=="add", SUBSYSTEM=="usb", ATTRS{idVendor}=="${k.vendor}", ATTRS{idProduct}=="${k.product}", RUN+="${toggleKbd}"
    ACTION=="remove", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ENV{PRODUCT}=="${k.productMatch}/*", RUN+="${toggleKbd}"
  '') externalKeyboards);
in
{
  services.udev.extraRules = udevRules;
}
