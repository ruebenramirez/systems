{ config, pkgs, ... }:
{
  environment.systemPackages = with pkgs; [
    acpilight
    gammastep
    kanshi
    mako
    rofi
    swayidle
    wdisplays
    wl-clipboard
    wtype
    xdg-utils
  ];

  environment.variables = {
    NIXOS_OZONE_WL = "1";
  };

  xdg.portal = {
    enable = true;
    wlr.enable = true;
    extraPortals = [
      pkgs.xdg-desktop-portal-gtk
      pkgs.xdg-desktop-portal-wlr
    ];
  };
  xdg.mime.enable = true;
  xdg.mime.defaultApplications = {
    "text/plain" = "nvim.desktop";
  };

  # Make the source-selection menu available to the screen-sharing portal
  systemd.user.services.xdg-desktop-portal-wlr.path = [ pkgs.rofi ];

  # kanshi manages displays my sway setup
  systemd.user.services.kanshi = {
    description = "kanshi dynamic display congfiguration daemon";
    wantedBy = [ "graphical-session.target" ];
    partOf = [ "graphical-session.target" ];
    after = [ "graphical-session.target" ];
    serviceConfig = {
      Type = "simple";
      ExecStart = ''${pkgs.kanshi}/bin/kanshi -c /etc/kanshi/config'';
    };
  };

  environment.etc."kanshi/config" = {
    text = ''
      profile thinkpad_undocked {
        output "Lenovo Group Limited 0x403A Unknown" mode 1920x1200 position 0,0
      }

      profile thinkpad_desk {
        output "Lenovo Group Limited 0x403A Unknown" mode 1920x1200 position 0,0 scale 1.00
        output "LG Electronics LG HDR 4K 406NTZNA2149" mode 3840x2160 position 1920,0 scale 1.10
      }

      profile thinkpad_three_monitor_desk {
        output "Lenovo Group Limited 0x403A Unknown" mode 1920x1200 position 0,0 scale 1.00
        output "LG Electronics LG HDR 4K 406NTZNA2149" mode 3840x2160 position 1920,-763 scale 1.10
        output "GWD ARZOPA 0x70320205" mode 2560x1600 position -213,1200 scale 1.20
      }

      profile thinkpad_external_usbc_monitor_left {
        output "Lenovo Group Limited 0x403A Unknown" mode 1920x1200 position 0,0
        output "GWD ARZOPA 0x70320205" mode 2560x1600 position 1920,0 scale 1.20
      }

      profile thinkpad_xreal_virtual_display {
        output "Lenovo Group Limited 0x403A Unknown" disable
        output "Nreal XREAL 1S Unknown" mode 1920x1200@120Hz position 0,0
        #output "Nreal XREAL 1S Unknown" mode 3840x1080 position 0,0
      }

      profile xps17_undocked {
        output "Sharp Corporation 0x1517 Unknown" mode 3840x2400@60Hz position 0,0 scale 2.00
      }

      profile xps17_desk {
        output "Sharp Corporation 0x1517 Unknown" mode 3840x2400@60Hz position 0,0 scale 2.00
        output "LG Electronics LG HDR 4K 406NTZNA2149" mode 3840x2160 position 2560,0 scale 1.10
      }
    '';
    mode="0644";
  };

}
