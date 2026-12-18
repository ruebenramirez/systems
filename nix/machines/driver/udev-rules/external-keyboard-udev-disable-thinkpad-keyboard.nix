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
    {
      name = "Keychron B11 Pro";
      vendor = "3434";
      product = "07b0";
      productMatch = "3434/7b0";
      # Connects over BT, 2.4GHz dongle, and wired; only the name match covers Bluetooth.
      # Verified on driver over BT: input device names "Keychron B11 Pro Keyboard"/"... Mouse".
      inputMatch = "*B11 Pro*";
    }
  ];

  takeoverIds = builtins.concatStringsSep "|" (map (k: "${k.vendor}:${k.product}") externalKeyboards);

  namedKeyboards = builtins.filter (k: k ? inputMatch) externalKeyboards;

  # Bash case patterns: quoting the whole pattern makes the globs literal, so escape
  # spaces instead (an unquoted space is a syntax error). The sentinel keeps the case
  # statement parseable if no entry has inputMatch (an empty pattern list is a bash
  # parse error that kills the toggle for every keyboard).
  inputPatterns =
    if namedKeyboards == [] then "no-input-match-keyboards"
    else builtins.concatStringsSep " | " (map (k: builtins.replaceStrings [" "] ["\\ "] k.inputMatch) namedKeyboards);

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

    for namefile in /sys/class/input/*/name; do
      [ -f "$namefile" ] || continue
      name="$(${pkgs.coreutils}/bin/cat "$namefile")"
      case "$name" in
        ${inputPatterns}) connected="$connected $name" ;;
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

  # ENV{NAME} comes from udev's input_id builtin and survives in the udev db for remove events;
  # ATTRS{} are already gone by then, so name matching must use ENV here.
  inputRules = builtins.concatStringsSep "\n" (map (k: ''
    ACTION=="add", SUBSYSTEM=="input", ENV{ID_INPUT_KEYBOARD}=="?*", ENV{NAME}=="${k.inputMatch}", RUN+="${toggleKbd}"
    ACTION=="remove", SUBSYSTEM=="input", ENV{NAME}=="${k.inputMatch}", RUN+="${toggleKbd}"
  '') namedKeyboards);
in
{
  services.udev.extraRules = udevRules + "\n" + inputRules;
}
