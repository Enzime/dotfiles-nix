{
  darwinModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      hermes-gateway = pkgs.writeShellApplication {
        name = "hermes-gateway";
        text = ''
          # Lets the script in the launchd agent stop it properly if Tern crashes
          trap "" HUP
          # Otherwise commands Hermes runs would take its tab for their own
          unset TERN_PANE TERN_PANE_SOCKET TERN_WINDOW_KEY TERN_WINDOW_SOCKET

          export PATH="${config.environment.systemPath}"

          # `hermes` starts its own gateway if it can't find one, which this replaces
          exec ${lib.getExe pkgs.hermes-agent} gateway run --external-supervisor --replace
        '';
      };
    in
    {
      environment.systemPackages = [ pkgs.hermes-agent ];

      # Matrix's encryption needs it, and its weaknesses aren't considered exploitable in practice:
      # https://matrix.org/blog/2024/08/libolm-deprecation/
      nixpkgs.config.permittedInsecurePackages = builtins.attrValues {
        hermes-agent = "olm-3.2.16";
      };

      # Overrides `~/.hermes/config.yaml`, which Hermes writes to itself
      environment.etc."hermes/config.yaml".source = (pkgs.formats.yaml { }).generate "hermes.yaml" {
        model.provider = "claude-subscription-directsdk-experimental";
        model.default = "opus";

        # Used once the Claude plan runs out, rather than paying for extra usage
        fallback_providers = [
          {
            provider = "openai-codex";
            model = "gpt-6.2-sol";
          }
        ];
        plugins.entries.claude-subscription-directsdk-experimental.settings = {
          extra_usage = "stop";
          extra_usage_reserve_percent = "97";
        };

        approvals.mode = "smart";
      };

      # Runs Hermes in a Tern tab, which gives it Tern's Full Disk Access, and ends when it does
      launchd.user.agents.hermes = {
        script = ''
          tern=/Applications/Tern.app/Contents/MacOS/tern
          state=~/.local/state/hermes-tab
          trap 'stopping=1' TERM

          tab() { "$tern" "$1" "$block" --window "$window" "''${@:2}"; }
          running() { [[ $pid && $(ps -o command= -p "$pid") =~ -hermes-gateway|gateway\ run ]]; }
          stop() {
            running && kill "$pid"
            while running; do sleep 0.2; done
          }
          close() {
            [[ $block ]] && tab close
            # Tern brings its tabs back as shells after a crash, so remember it until it's really gone
            "$tern" ls > /dev/null && : > "$state"
          }
          open() { "$tern" new "$1" Hermes --window "$window" --json -- ${lib.getExe hermes-gateway} | jq -e '.block // empty'; }

          # An earlier run may have left its tab open, and two gateways would corrupt Hermes's files
          IFS=: read -r window block pid < "$state"
          stop

          until [[ $stopping ]] || "$tern" ls > /dev/null; do
            # Nothing else starts it after a crash. It has to be launchd that does, since it wouldn't
            # have Tern's permissions if it were started from here
            launchctl kickstart "gui/$UID/so.stencil.tern.daemon"
            sleep 1
          done
          [[ $stopping ]] && exit
          close

          # The first window (""), unless only others are open, as I wouldn't see the tab there
          window=$("$tern" inspect --json |
            jq -r '[.clients[] | select(.kind == "window" and .window != "quick").window] | min // ""')
          # The session stays when its last tab closes
          block=$(open tab || open session) || exit 1
          pid=$(tab process --json | jq '.child.pid // empty')
          echo "$window:$block:$pid" > "$state"

          # Hermes is a child of Tern, so its parent becomes launchd if Tern crashes
          while [[ ! $stopping ]] && running && (($(ps -o ppid= -p "$pid") > 1)); do
            # Also ends when Tern updates itself, which leaves programs running
            tab wait --until exit &
            wait $!
            sleep 1
          done
          if [[ $stopping ]]; then
            stop
            close
          fi
        '';
        serviceConfig.RunAtLoad = true;
        serviceConfig.KeepAlive = true;
        # The most launchd allows, as Hermes finishes scheduled jobs before it stops
        serviceConfig.ExitTimeOut = 60;
      };
    };
}
