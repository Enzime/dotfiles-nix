{
  wayland.windowManager.sway.config.workspaceOutputAssign = [
    {
      workspace = "101";
      output = "VGA-1";
    }
  ];

  wayland.windowManager.sway.config.startup = [ { command = "firefox"; } ];
}
