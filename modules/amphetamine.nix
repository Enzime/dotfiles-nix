{
  darwinModule =
    {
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

        user, agent, settings_file = sys.argv[1:]
        with open(settings_file) as file:
            settings = json.load(file)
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
      programs.mas.packages.Amphetamine = 937984704;

      launchd.user.agents.amphetamine = {
        command = ''"/Applications/Amphetamine.app/Contents/MacOS/Amphetamine"'';
        serviceConfig.RunAtLoad = true;
      };

      # Not `system.defaults`, as Amphetamine has to be stopped meanwhile
      system.activationScripts.postActivation.text = ''
        ${lib.getExe importSettings} \
          ${user} \
          ${config.launchd.user.agents.amphetamine.serviceConfig.Label} \
          ${pkgs.writers.writeJSON "amphetamine-settings.json" settings} \
          || echo "warning: Amphetamine's settings weren't updated" >&2
      '';
    };
}
