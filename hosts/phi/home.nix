{
  wayland.windowManager.sway.config.output = {
    DP-3 = {
      mode = "2560x1440@165.080Hz";
      position = "0 0";
      adaptive_sync = "on";
    };
    DP-1 = {
      mode = "2560x1440@165.080Hz";
      position = "2560 0";
      adaptive_sync = "on";
    };
  };

  wayland.windowManager.sway.config.workspaceOutputAssign = [
    {
      workspace = "101";
      output = "DP-3";
    }
    {
      workspace = "201";
      output = "DP-1";
    }
  ];
}
