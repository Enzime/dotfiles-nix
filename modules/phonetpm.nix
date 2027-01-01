{
  darwinModule =
    {
      config,
      inputs,
      user,
      pkgs,
      lib,
      ...
    }:
    let
      phonetpm = inputs.phonetpm.packages.${pkgs.stdenv.hostPlatform.system}.default;
      inherit (config.users.users.${user}) home;

      phonetpm-daemon = pkgs.writeShellApplication {
        name = "phonetpm-daemon";
        text = ''
          # `phonetpm pair` writes config.toml before it connects to the phone. The
          # daemon uses the same iroh identity, and relays only talk to whichever
          # connected last, so starting it now would cut the pairing off
          while /usr/bin/pgrep -qxU "$UID" phonetpm; do
            sleep 1
          done
          exec ${lib.getExe phonetpm} daemon
        '';
      };
    in
    {
      # Includes `age-plugin-phone`, which `age` looks for on PATH
      environment.systemPackages = [ phonetpm ];

      launchd.user.agents.phonetpm = {
        command = lib.getExe phonetpm-daemon;
        serviceConfig = {
          # The daemon exits with an error until the Mac is paired with a phone.
          # This starts it once `phonetpm pair` has written its config, and at login
          KeepAlive.PathState."${home}/Library/Application Support/phonetpm/config.toml" = true;
          EnvironmentVariables = {
            # Only logs errors by default
            RUST_LOG = "phonetpm=info";
            NO_COLOR = "1";
          };
          StandardOutPath = "${home}/Library/Logs/phonetpm.log";
          StandardErrorPath = "${home}/Library/Logs/phonetpm.log";
        };
      };
    };
}
