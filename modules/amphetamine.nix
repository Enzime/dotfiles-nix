{
  darwinModule =
    {
      options,
      config,
      user,
      pkgs,
      lib,
      ...
    }:
    let
      settings = {
        # Only used when no trigger is active, as each trigger has its own
        "Allow Screen Saver" = 0;
        "Enable Triggers" = 1;
        "Icon Style" = 13;
        "Lower Icon Opacity" = 1;
        "Trigger Data" = [
          {
            Name = "Home";
            Enabled = true;
            # Wi-Fi network, whose name is added as `SSID` when importing, and power
            # adapter. Both have to match
            TypeIDs = [
              "2"
              "8"
            ];
            # "Only when power adapter is connected", which ignores the other five
            RequireAC = "1";
            RequireNoAC = "0";
            ActivateOnAC = "0";
            ActivateOnNoAC = "0";
            AndOr = "0";
            BatteryThreshold = "0.000000";
            AllowSysSleepOnClsdDisp = false;
            # Any `AllowScreenSaver` allows the screen saver, even `false`. Without it
            # these do nothing, but Amphetamine adds them when it starts, so without
            # them every deploy would find a difference and restart it
            "Screen Saver Delay" = 5;
            "Screen Saver Exceptions" = [ ];
          }
        ];
      };

      importSettings = pkgs.writers.writePython3Bin "import-amphetamine-settings" { } ''
        import contextlib
        import json
        import os
        import plistlib
        import pwd
        import signal
        import subprocess
        import sys
        import time

        DOMAIN = "com.if.Amphetamine"

        user, agent, settings_file, ssid_file = sys.argv[1:]
        with open(settings_file) as file:
            settings = json.load(file)
        with open(ssid_file) as file:
            ssid = file.read().removesuffix("\n")
        if not ssid.strip():
            sys.exit(f"{ssid_file} is blank")
        settings["Trigger Data"][0]["SSID"] = ssid
        uid = str(pwd.getpwnam(user).pw_uid)
        service = f"gui/{uid}/{agent}"


        # The exit code is None if the command hung
        def as_user(*command, stdin=None):
            process = subprocess.Popen(
                ["launchctl", "asuser", uid, "sudo", f"--user={user}", "--", *command],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            try:
                stdout, _ = process.communicate(stdin, timeout=20)
                return process.returncode, stdout
            except subprocess.TimeoutExpired:
                # Or it could still write once Amphetamine is running again
                with contextlib.suppress(OSError):
                    os.killpg(process.pid, signal.SIGKILL)
                return None, b""


        def different():
            code, stdout = as_user("defaults", "export", DOMAIN, "-")
            current = plistlib.loads(stdout) if code == 0 else None
            if not current:
                sys.exit(
                    "can't read Amphetamine's settings, was it ever opened "
                    "and does the deploy have Full Disk Access?"
                )
            return [name for name in settings if current.get(name) != settings[name]]


        def stop():
            for how in "-TERM", "-KILL":
                end = time.monotonic() + 10
                while time.monotonic() < end:
                    # Only 1 means that it isn't running, anything else may be an error
                    if as_user("pkill", how, "-U", uid, "-x", "Amphetamine")[0] == 1:
                        return
                    time.sleep(0.5)
            sys.exit("can't stop Amphetamine")


        def start():
            for _ in range(3):
                if as_user("launchctl", "kickstart", service)[0] == 0:
                    return
                time.sleep(1)
            sys.exit("can't start Amphetamine again, open it by hand")


        names = different()
        if not names:
            sys.exit()
        if as_user("launchctl", "print", service)[0] != 0:
            sys.exit(f"{agent} isn't loaded, so it couldn't start Amphetamine again")
        plist = plistlib.dumps(settings)
        print("setting Amphetamine's", ", ".join(names), file=sys.stderr)

        # Finish even if the deploy is interrupted, or Amphetamine could stay stopped
        for number in signal.SIGINT, signal.SIGQUIT, signal.SIGTERM, signal.SIGHUP:
            signal.signal(number, signal.SIG_IGN)
        try:
            stop()
            as_user("defaults", "import", DOMAIN, "-", stdin=plist)
            if different():
                sys.exit("importing Amphetamine's settings didn't work")
        finally:
            start()
      '';
    in
    {
      imports = [
        {
          config = lib.optionalAttrs (options ? clan) {
            clan.core.vars.generators.amphetamine = {
              prompts.ssid.description = "Name of the Wi-Fi network at home";
              prompts.ssid.persist = true;
              files.ssid.neededFor = "activation";
            };
          };
        }
      ];

      environment.systemPackages = [ pkgs.amphetamine ];

      launchd.user.agents.amphetamine = {
        command = ''"/Applications/Nix Apps/Amphetamine.app/Contents/MacOS/Amphetamine"'';
        serviceConfig.RunAtLoad = true;
        # Its path stays the same, so without this an update would only run after a login
        serviceConfig.EnvironmentVariables.AMPHETAMINE_PACKAGE = "${pkgs.amphetamine}";
      };

      # Not `system.defaults`, as Amphetamine has to be stopped meanwhile
      system.activationScripts.postActivation.text = ''
        ${lib.getExe importSettings} \
          ${user} \
          ${config.launchd.user.agents.amphetamine.serviceConfig.Label} \
          ${pkgs.writers.writeJSON "amphetamine-settings.json" settings} \
          ${config.clan.core.vars.generators.amphetamine.files.ssid.path} \
          || echo "warning: Amphetamine's settings weren't updated" >&2
      '';
    };
}
