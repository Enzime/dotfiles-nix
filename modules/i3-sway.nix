{
  imports = [ "graphical-minimal" ];

  nixosModule = {
    # Allows storage devices to be controlled over D-Bus
    services.udisks2.enable = true;
    # Used as an abstraction over udisks2 by file managers
    services.gvfs.enable = true;

    services.gnome.gnome-keyring.enable = true;
    programs.seahorse.enable = true;
    programs.evince.enable = true;
  };

  homeModule =
    {
      inputs,
      pkgs,
      lib,
      ...
    }:
    let
      sharedConfig = {
        bars = [ ];

        window = {
          titlebar = false;
          border = 1;
        };

        colors = {
          focused = {
            border = "#4c7899";
            background = "#e61f00";
            text = "#ffffff";
            indicator = "#00ccff";
            childBorder = "#e61f00";
          };
          focusedInactive = {
            border = "#333333";
            background = "#0a0a0a";
            text = "#ffffff";
            indicator = "#484e50";
            childBorder = "#0a0a0a";
          };
          unfocused = {
            border = "#333333";
            background = "#0d0c0c";
            text = "#888888";
            indicator = "#292d2e";
            childBorder = "#0d0c0c";
          };
        };

        modifier = "Mod1";

        keybindings =
          let
            mod = sharedConfig.modifier;
            i3-ws = lib.getExe inputs.i3-ws.packages.${pkgs.stdenv.hostPlatform.system}.default;
          in
          {
            "XF86AudioMute" = "exec ${lib.getExe pkgs.pamixer} -t";
            "XF86AudioLowerVolume" = "exec ${lib.getExe pkgs.pamixer} -d 5";
            "XF86AudioRaiseVolume" = "exec ${lib.getExe pkgs.pamixer} -i 5";

            "${mod}+Return" = "exec ${lib.getExe pkgs.alacritty}";

            "Mod4+e" = "exec ${lib.getExe pkgs.powermenu}";

            "${mod}+Shift+q" = "kill";
            "${mod}+d" = "exec ${lib.getExe' pkgs.bemenu "bemenu-run"} -l 30";

            "Control+${mod}+Left" = "focus output left";
            "Control+${mod}+Right" = "focus output right";

            "${mod}+Left" = "focus left";
            "${mod}+Down" = "focus down";
            "${mod}+Up" = "focus up";
            "${mod}+Right" = "focus right";

            "Control+${mod}+h" = "focus output left";
            "Control+${mod}+l" = "focus output right";

            "${mod}+h" = "focus left";
            "${mod}+j" = "focus down";
            "${mod}+k" = "focus up";
            "${mod}+l" = "focus right";

            "Control+${mod}+Shift+Left" = "move container to output left; focus output left";
            "Control+${mod}+Shift+Right" = "move container to output right; focus output right";

            "${mod}+Shift+Left" = "move left";
            "${mod}+Shift+Down" = "move down";
            "${mod}+Shift+Up" = "move up";
            "${mod}+Shift+Right" = "move right";

            "Control+${mod}+Shift+h" = "move container to output left; focus output left";
            "Control+${mod}+Shift+l" = "move container to output right; focus output right";

            "${mod}+Shift+h" = "move left";
            "${mod}+Shift+j" = "move down";
            "${mod}+Shift+k" = "move up";
            "${mod}+Shift+l" = "move right";

            "${mod}+Shift+v" = "split h";
            "${mod}+v" = "split v";
            "${mod}+f" = "fullscreen toggle";

            "${mod}+s" = "layout stacking";
            "${mod}+w" = "layout tabbed";
            "${mod}+e" = "layout toggle split";

            "${mod}+Shift+space" = "floating toggle";
            "${mod}+space" = "focus mode_toggle";

            "${mod}+a" = "focus parent";

            "${mod}+o" = "mode osu";
            "${mod}+r" = "mode resize";

            # switch between workspaces on the current monitor
            "${mod}+1" = "exec ${i3-ws} --ws 1";
            "${mod}+2" = "exec ${i3-ws} --ws 2";
            "${mod}+3" = "exec ${i3-ws} --ws 3";
            "${mod}+4" = "exec ${i3-ws} --ws 4";
            "${mod}+5" = "exec ${i3-ws} --ws 5";
            "${mod}+6" = "exec ${i3-ws} --ws 6";
            "${mod}+7" = "exec ${i3-ws} --ws 7";
            "${mod}+8" = "exec ${i3-ws} --ws 8";
            "${mod}+9" = "exec ${i3-ws} --ws 9";
            "${mod}+0" = "exec ${i3-ws} --ws 10";

            "${mod}+Shift+1" = "exec ${i3-ws} --ws --shift 1";
            "${mod}+Shift+2" = "exec ${i3-ws} --ws --shift 2";
            "${mod}+Shift+3" = "exec ${i3-ws} --ws --shift 3";
            "${mod}+Shift+4" = "exec ${i3-ws} --ws --shift 4";
            "${mod}+Shift+5" = "exec ${i3-ws} --ws --shift 5";
            "${mod}+Shift+6" = "exec ${i3-ws} --ws --shift 6";
            "${mod}+Shift+7" = "exec ${i3-ws} --ws --shift 7";
            "${mod}+Shift+8" = "exec ${i3-ws} --ws --shift 8";
            "${mod}+Shift+9" = "exec ${i3-ws} --ws --shift 9";
            "${mod}+Shift+0" = "exec ${i3-ws} --ws --shift 10";

            # switch monitors
            "Control+${mod}+1" = "exec ${i3-ws} 1";
            "Control+${mod}+2" = "exec ${i3-ws} 2";
            "Control+${mod}+3" = "exec ${i3-ws} 3";
            "Control+${mod}+4" = "exec ${i3-ws} 4";
            "Control+${mod}+5" = "exec ${i3-ws} 5";
            "Control+${mod}+6" = "exec ${i3-ws} 6";
            "Control+${mod}+7" = "exec ${i3-ws} 7";
            "Control+${mod}+8" = "exec ${i3-ws} 8";
            "Control+${mod}+9" = "exec ${i3-ws} 9";
            "Control+${mod}+0" = "exec ${i3-ws} 10";

            "Control+${mod}+Shift+1" = "exec ${i3-ws} --shift 1";
            "Control+${mod}+Shift+2" = "exec ${i3-ws} --shift 2";
            "Control+${mod}+Shift+3" = "exec ${i3-ws} --shift 3";
            "Control+${mod}+Shift+4" = "exec ${i3-ws} --shift 4";
            "Control+${mod}+Shift+5" = "exec ${i3-ws} --shift 5";
            "Control+${mod}+Shift+6" = "exec ${i3-ws} --shift 6";
            "Control+${mod}+Shift+7" = "exec ${i3-ws} --shift 7";
            "Control+${mod}+Shift+8" = "exec ${i3-ws} --shift 8";
            "Control+${mod}+Shift+9" = "exec ${i3-ws} --shift 9";
            "Control+${mod}+Shift+0" = "exec ${i3-ws} --shift 10";
          };

        modes = {
          osu = {
            End = "mode default";
          };
          resize = {
            h = "resize shrink width 2 px or 2 ppt";
            j = "resize grow height 2 px or 2 ppt";
            k = "resize shrink height 2 px or 2 ppt";
            l = "resize grow width 2 px or 2 ppt";

            Left = "resize shrink width 2 px or 2 ppt";
            Down = "resize grow height 2 px or 2 ppt";
            Up = "resize shrink height 2 px or 2 ppt";
            Right = "resize grow width 2 px or 2 ppt";

            "Shift+h" = "resize shrink width 20 px or 20 ppt";
            "Shift+j" = "resize grow height 20 px or 20 ppt";
            "Shift+k" = "resize shrink height 20 px or 20 ppt";
            "Shift+l" = "resize grow width 20 px or 20 ppt";

            "Shift+Left" = "resize shrink width 20 px or 20 ppt";
            "Shift+Down" = "resize grow height 20 px or 20 ppt";
            "Shift+Up" = "resize shrink height 20 px or 20 ppt";
            "Shift+Right" = "resize grow width 20 px or 20 ppt";

            Escape = "mode default";
          };
        };
      };
    in
    {
      xsession.windowManager.i3.config = sharedConfig;
      wayland.windowManager.sway.config = sharedConfig;

      home.packages = builtins.attrValues {
        inherit (pkgs) bemenu powermenu thunar;
      };

      programs.alacritty.enable = true;
      programs.feh.enable = true;
      services.udiskie.enable = true;

      programs.feh = {
        buttons = {
          zoom_in = 4;
          zoom_out = 5;
        };

        keybindings = {
          save_image = null;
          delete = null;
        };
      };

      systemd.user.services.pantheon-polkit-agent = {
        Unit = {
          Description = "Pantheon Polkit Agent";
          After = [ "graphical-session-pre.target" ];
          PartOf = [ "graphical-session.target" ];
        };

        Install = {
          WantedBy = [ "graphical-session.target" ];
        };

        Service = {
          ExecStart = "${pkgs.pantheon.pantheon-agent-polkit}/libexec/policykit-1-pantheon/io.elementary.desktop.agent-polkit";
          Restart = "on-failure";
        };
      };

      preservation.directories = [ ".local/share/keyrings" ];
    };
}
