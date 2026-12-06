let
  # macOS hosts control phi
  senderSettings = {
    clients = [
      {
        # As we don't open the firewall, phi is only reachable over Tailscale. Lan Mouse
        # resolves `hostname` with its own resolver instead of macOS's so use phi-nixos's
        # fixed Tailscale address. Windows on phi will be a separate tailnet node so its
        # Tailscale address has to be added here once it has joined
        ips = [ "100.102.87.29" ];
        # Until `lan-mouse-follow` moves phi to whichever side has no Dell
        # showing hyperion, see modules/display-follow.nix
        position = "right";
        activate_on_startup = true;
      }
    ];
  };

  # Linux hosts are controlled by the macOS hosts
  receiverSettings = {
    # Skip probing the portal backends as Sway and the greeter don't provide them
    capture_backend = "layer-shell";
    emulation_backend = "wlroots";
    # SHA-256 fingerprints of the Lan Mouse certificates allowed to send input, see
    # "General" in the Lan Mouse GUI or run
    # `openssl x509 -in ~/.config/lan-mouse/lan-mouse.pem -noout -fingerprint -sha256`
    authorized_fingerprints = {
      "d6:1f:ed:37:39:d1:a7:6f:02:23:b6:f4:04:85:53:5f:a7:52:84:a1:ec:3f:5c:d1:87:3a:d8:22:38:06:20:d6" =
        "hyperion-macos";
    };
  };
in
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
      # `daemon` doesn't prompt for Accessibility and Input Monitoring, they have
      # to be granted manually in System Settings. macOS grants them to the first
      # program launchd starts, so this has to be Lan Mouse rather than a script
      launchd.user.agents.lan-mouse = {
        # nix-darwin starts the agent before Home Manager links `~/.config/lan-mouse/config.toml`
        # and Lan Mouse creates an empty one if it's missing, which Home Manager then refuses
        # to clobber, so read the config from the store instead
        command = "${lib.getExe pkgs.lan-mouse} --config ${
          (pkgs.formats.toml { }).generate "lan-mouse-config.toml" senderSettings
        } daemon";
        serviceConfig.RunAtLoad = true;
        serviceConfig.KeepAlive = true;
      };

      # Lan Mouse starts with phi at the position in its config, so whenever it
      # (re)creates its socket, put phi back where display-follow's hooks last put it
      launchd.user.agents.lan-mouse-follow = {
        command = "${pkgs.writeShellScript "lan-mouse-follow-on-start" ''
          until ${lib.getExe pkgs.lan-mouse} cli list > /dev/null; do
            sleep 1
          done
          exec ${lib.getExe pkgs.lan-mouse-follow}
        ''}";
        serviceConfig.WatchPaths = [
          "${config.users.users.${user}.home}/Library/Caches/lan-mouse-socket.sock"
        ];
        serviceConfig.RunAtLoad = true;
      };
    };

  nixosModule =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      lanMouseGreeter = pkgs.writeShellScript "lan-mouse-greeter" ''
        # The user session's Lan Mouse may still be holding the port after logging out
        until ${lib.getExe pkgs.lan-mouse} daemon; do
          sleep 1
        done &

        # Lan Mouse outlives its compositor and greetd doesn't clean up after the greeter
        # so stop it once Sway exits to free the port for the user session's Lan Mouse
        ${lib.getExe' pkgs.sway "swaymsg"} -mt subscribe '[]' || true
        kill 0
      '';
    in
    lib.mkIf config.services.greetd.enable {
      # Allows typing into the login screen, only the greeter's Sway includes `/etc/sway/config.d`
      environment.etc."sway/config.d/lan-mouse.conf".text = ''
        exec ${lanMouseGreeter}
      '';

      home-manager.users.greeter = {
        xdg.configFile."lan-mouse/config.toml".source =
          (pkgs.formats.toml { }).generate "lan-mouse-config.toml"
            receiverSettings;
      };
    };

  homeModule =
    { pkgs, lib, ... }:
    let
      inherit (pkgs.stdenv) hostPlatform;
    in
    {
      home.packages = [ pkgs.lan-mouse ];

      # Read-only so changes made in the GUI only last until Lan Mouse restarts
      xdg.configFile."lan-mouse/config.toml".source =
        (pkgs.formats.toml { }).generate "lan-mouse-config.toml"
          (if hostPlatform.isDarwin then senderSettings else receiverSettings);

      systemd.user.services.lan-mouse = lib.mkIf hostPlatform.isLinux {
        Unit = {
          Description = "Lan Mouse";
          After = [ "graphical-session.target" ];
          PartOf = [ "graphical-session.target" ];
        };

        Service = {
          ExecStart = "${lib.getExe pkgs.lan-mouse} daemon";
          Restart = "on-failure";
          # The greeter's Lan Mouse may still be holding the port right after logging in
          RestartSec = 1;
        };

        Install = {
          WantedBy = [ "graphical-session.target" ];
        };
      };
    };
}
