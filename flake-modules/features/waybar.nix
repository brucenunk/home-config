let
  doricWaybarThemes = {
    xdg.configFile."waybar/themes" = {
      source = ../../config/waybar/themes;
      recursive = true;
    };
  };
in
{
  flake.modules.homeManager = {
    doric-waybar-themes = doricWaybarThemes;

    waybar =
      { config, lib, pkgs, ... }:
      let
        inherit (config.brucenunk.homeManager.waybar) temperatureHwmonName;
        showTemperature = temperatureHwmonName != null;
      in
      {
        imports = [ doricWaybarThemes ];

        options.brucenunk.homeManager.waybar.temperatureHwmonName = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Hwmon device whose temp1_input reports CPU package temperature.";
        };

        config.home.packages = [ pkgs.util-linux ];

        config.programs.waybar = {
          enable = true;

          settings = [
            {
              layer = "top";
              position = "bottom";
              height = 38;
              spacing = 8;
              reload_style_on_change = true;

              modules-center = [ "clock" ];

              modules-right = [
                "network"
                "custom/separator"
                "cpu"
                "memory"
              ] ++ lib.optional showTemperature "temperature" ++ [
                "custom/separator"
                "pulseaudio"
                "custom/separator"
                "battery"
                "tray"
              ];

              "custom/separator" = {
                format = "·";
                tooltip = false;
              };

              clock = {
                format = "{:%a %d %b  %H:%M}";
                tooltip-format = "<big>{:%B %Y}</big>\n<tt><small>{calendar}</small></tt>";
              };

              cpu = {
                format = "CPU {usage}%";
                interval = 2;
              };

              memory = {
                format = "RAM {percentage}%";
                interval = 5;
                tooltip-format = "RAM: {used:.1f} / {total:.1f} GiB\nSwap: {swapUsed:.1f} / {swapTotal:.1f} GiB";
              };

              temperature = lib.mkIf showTemperature {
                hwmon-name = temperatureHwmonName;
                input-filename = "temp1_input";
                critical-threshold = 95;
                format = "{temperatureC}°C";
                interval = 5;
                tooltip-format = "CPU package: {temperatureC}°C";
              };

              pulseaudio = {
                format = "Vol {volume}%";
                format-muted = "Muted";
                on-click = "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle";
                on-scroll-up = "wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.05+ -l 1.0";
                on-scroll-down = "wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.05-";
              };

              network = {
                format-wifi = "{essid} {signalStrength}%";
                format-ethernet = "Ethernet";
                format-disconnected = "Offline";
                tooltip-format = "{ifname}: {ipaddr}/{cidr}";
                tooltip-format-wifi = "{essid} ({signalStrength}%)\n{ipaddr}/{cidr}";
                tooltip-format-disconnected = "Network disconnected";
              };

              battery = {
                states = {
                  warning = 30;
                  critical = 15;
                };
                format = "Bat {capacity}%";
                format-charging = "Bat {capacity}% +";
                format-plugged = "Bat {capacity}% AC";
                tooltip-format = "{timeTo} at {power} W";
              };

              tray = {
                icon-size = 16;
                spacing = 8;
              };
            }
          ];
        };

        config.xdg.configFile = {
          "waybar/style.css".source = ../../config/waybar/style.css;
          "waybar/doric-waybar" = {
            source = ../../config/waybar/doric-waybar;
            executable = true;
          };
          "waybar/doric-waybar-theme" = {
            source = ../../config/waybar/doric-waybar-theme;
            executable = true;
          };
        };
      };
  };
}
