{
  nixosModule =
    {
      config,
      user,
      pkgs,
      lib,
      ...
    }:
    {
      services.greetd.enable = true;
      services.displayManager.regreet.enable = true;

      services.displayManager.regreet.font.name = "DejaVu Sans";
      services.displayManager.regreet.font.size = 12;
      services.displayManager.regreet.font.package = pkgs.dejavu_fonts;

      services.greetd.settings.default_session.command =
        "${lib.getExe' pkgs.dbus "dbus-run-session"} ${lib.getExe pkgs.sway} --config ${pkgs.writeText "greetd-sway-config" ''
          exec "${lib.getExe pkgs.wayvnc} &"
          exec "${lib.getExe pkgs.regreet}; swaymsg exit"

          # Use the same monitor layout as the logged in sway session
          ${lib.concatLines (
            lib.mapAttrsToList (
              name: settings:
              "output ${name} ${lib.concatStringsSep " " (lib.mapAttrsToList (k: v: "${k} ${v}") settings)}"
            ) config.home-manager.users.${user}.wayland.windowManager.sway.config.output
          )}
          include /etc/sway/config.d/*
        ''}";

      users.users.greeter.home = "/var/greeter";
      users.users.greeter.createHome = true;

      home-manager.users.greeter = {
        # As we don't open the firewall, it should only be accessible over Tailscale
        xdg.configFile."wayvnc/config".text = ''
          address=0.0.0.0
        '';

        home.stateVersion = "26.05";
      };
    };
}
