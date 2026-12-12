{
  imports = [ "wireless" ];

  nixosModule =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {
      time.timeZone = lib.mkForce null;
      services.automatic-timezoned.enable = true;
      services.geoclue2.enableDemoAgent = lib.mkForce true;
      services.geoclue2.geoProviderUrl = "https://beacondb.net/v1/geolocate";

      systemd.services.restore-timezone = lib.mkIf config.preservation.enable {
        description = "Restore /etc/localtime from /persist";
        wantedBy = [ "multi-user.target" ];
        unitConfig.RequiresMountsFor = "/persist";
        serviceConfig.Type = "oneshot";
        # We want to run `ExecStop` when the computer is shutting down
        serviceConfig.RemainAfterExit = true;
        serviceConfig.ExecStart = lib.getExe (
          pkgs.writeShellApplication {
            name = "restore-timezone";
            text = ''
              if [[ -L /persist/etc/localtime ]]; then
                cp -av /persist/etc/localtime /etc/localtime
              fi
            '';
          }
        );
        serviceConfig.ExecStop = lib.getExe (
          pkgs.writeShellApplication {
            name = "persist-timezone";
            text = ''
              mkdir -p /persist/etc
              cp -av /etc/localtime /persist/etc/localtime
            '';
          }
        );
      };

      services.libinput.enable = true;

      services.udev.extraHwdb = ''
        evdev:name:AT Translated Set 2 keyboard:dmi:*
          KEYBOARD_KEY_3a=esc
      '';

      services.logind.settings.Login = {
        HandlePowerKey = "lock";
        HandleLidSwitch = "suspend-then-hibernate";
        HandleLidSwitchExternalPower = "lock";
      };

      systemd.sleep.settings.Sleep.HibernateDelaySec = "5m";

      programs.captive-browser.enable = true;
    };

  darwinModule =
    {
      user,
      pkgs,
      lib,
      ...
    }:
    {
      time.timeZone = lib.mkForce null;

      environment.systemPackages = builtins.attrValues {
        inherit (pkgs) aldente betterdisplay ice-bar;
      };

      system.defaults.CustomUserPreferences."pro.betterdisplay.BetterDisplay" = {
        # Handle the volume keys for every audio device, so the macOS volume OSD
        # shows on the focused screen rather than the main display
        audioMediaKeyAssumeControlMode = "alwaysAll";
      };

      launchd.user.agents.alDente = {
        command = ''"/Applications/Nix Apps/AlDente.app/Contents/MacOS/AlDente"'';
        serviceConfig.RunAtLoad = true;
      };

      system.defaults.trackpad.Clicking = true;

      # WORKAROUND: Setting this via `system.defaults` won't check the checkbox
      #             in System Preferences > Trackpad
      system.activationScripts.extraActivation.text = ''
        launchctl asuser "$(id -u ${user})" sudo -u ${user} defaults -currentHost write -g com.apple.mouse.tapBehavior -int 1

        nvram StartupMute=%01
      '';

      security.pam.services.sudo_local.touchIdAuth = true;
      security.pam.services.sudo_local.reattach = true;

      # WORKAROUND: Using Override Local DNS with tailscaled on macOS leads to
      # DNS not working for a long time after reconnecting to the internet.
      services.tailscale.overrideLocalDns = false;

      networking.dns = [ "1.1.1.1" ];
    };

  homeModule =
    { pkgs, lib, ... }:
    let
      inherit (lib) mkIf;
      inherit (pkgs.stdenv) hostPlatform;

      keybindings = {
        "XF86MonBrightnessDown" = "exec ${lib.getExe pkgs.brightnessctl} set 10%-";
        "XF86MonBrightnessUp" = "exec ${lib.getExe pkgs.brightnessctl} set +10%";
      };
    in
    mkIf hostPlatform.isLinux {
      wayland.windowManager.sway.config.input = {
        "type:touchpad" = {
          tap = "enabled";
        };
      };

      xsession.windowManager.i3.config.keybindings = keybindings;
      wayland.windowManager.sway.config.keybindings = keybindings;

      services.polybar.config = {
        "bar/base" = {
          modules-right = lib.mkForce "dotfiles battery wireless ethernet fs memory date";
        };

        "module/battery" = {
          type = "internal/battery";
          full-at = 98;

          time-format = "%H:%M";

          label-discharging = "DIS %percentage%% %time% remaining";
          label-charging = "CHG %percentage%% %time% till full";
          label-full = "BAT FULL 100%";
        };
      };
    };
}
