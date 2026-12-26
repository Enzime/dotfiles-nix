{
  darwinModule =
    {
      config,
      user,
      pkgs,
      lib,
      ...
    }:
    {
      launchd.user.agents.display-follow = {
        command = "${lib.getExe pkgs.display-follow} run";
        serviceConfig = {
          RunAtLoad = true;
          # It exits 0 when another instance is running or a private API is
          # missing, so only restart it after a crash
          KeepAlive.SuccessfulExit = false;
          ProcessType = "Background";
          # Stopping it turns displays back on, which can take over 10 seconds each
          ExitTimeOut = 60;
          # Rotated to `display-follow.log.1` past 5 MiB
          StandardOutPath = "${config.users.users.${user}.home}/Library/Logs/display-follow.log";
          StandardErrorPath = "${config.users.users.${user}.home}/Library/Logs/display-follow.log";
        };
      };

      system.defaults.CustomUserPreferences."pro.betterdisplay.BetterDisplay" = {
        # "Auto-connect all displays when no connected displays left" turns every
        # display back on after display-follow turns off the last one. A running
        # BetterDisplay picks up the change straight away
        connectAllOnNoneLeft = false;
        # Only turns the built-in screen back on with the setting above, so
        # `manageBuiltin` does this instead
        disconnectBuiltInOnExternal = false;
      };
    };

  homeModule =
    { pkgs, lib, ... }:
    let
      # Both Dells have the same name, so tell `lan-mouse-follow` which one it is
      lanMouseFollow = side: {
        onAway = "${lib.getExe pkgs.lan-mouse-follow} ${side}";
        onBack = "${lib.getExe pkgs.lan-mouse-follow} ${side}";
      };
    in
    {
      # Reloaded on change, no restart needed
      xdg.configFile."display-follow/config.json".text = builtins.toJSON {
        # Turn off the last display too, leaving the Mac with no display while
        # both Dells show other inputs
        allowNoDisplays = true;
        # Keep the built-in screen off while a Dell is plugged in and switched on
        manageBuiltin = true;
        monitors = [
          # Right monitor, on the built-in HDMI port
          {
            name = "DELL S2721DGF";
            vendor = 4268;
            model = 16858;
            serial = 1262965324;
            # HDMI-1
            macInput = 17;
            action = "disable";
            inherit (lanMouseFollow "right") onAway onBack;
          }
          # Left monitor, on a Cable Matters USB-C to HDMI adapter, as DDC
          # through a UGREEN CM565 jams after the Mac turns the display back on
          # while the monitor shows another input
          {
            name = "DELL S2721DGF";
            vendor = 4268;
            model = 16859;
            serial = 1262967116;
            # HDMI-2
            macInput = 18;
            action = "disable";
            inherit (lanMouseFollow "left") onAway onBack;
          }
        ];
      };
    };
}
