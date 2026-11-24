{
  # KNOWN ISSUE: when both Dells switch away, one stays on, as display-follow
  #              never turns off the last active display and BetterDisplay
  #              keeps the built-in display off while an external one is
  #              connected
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
          # Rotated to `display-follow.log.1` past 5 MiB
          StandardOutPath = "${config.users.users.${user}.home}/Library/Logs/display-follow.log";
          StandardErrorPath = "${config.users.users.${user}.home}/Library/Logs/display-follow.log";
        };
      };
    };

  homeModule = {
    # Reloaded on change, no restart needed
    xdg.configFile."display-follow/config.json".text = builtins.toJSON {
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
        }
      ];
    };
  };
}
