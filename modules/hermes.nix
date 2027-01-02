{
  darwinModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      # My accounts, which Hermes only takes orders from when the device is verified with the identity
      # here, whatever the server says mine is. Has to be updated after resetting it. Sable shows it as
      # `sender_identity.master_key` in the encryption details of my own messages
      masterKeys = {
        "@enzime:agents.enzim.ee" = "f8RuOCR1dm2p8pQHR5KW22JQQbmlppAqZJ0+Co7TBFc";
        "@enzime:nixos.dev" = "t8lvljzGcpXlsZKJ/tHp6cq8jHxcwqEciLoF73RUnt8";
      };

      timeout = lib.getExe' pkgs.coreutils "timeout";

      hermes-gateway = pkgs.writeShellApplication {
        name = "hermes-gateway";
        text = ''
          # Lets the script in the launchd agent stop it properly if Tern crashes
          trap "" HUP
          # Otherwise commands Hermes runs would take its tab for their own
          unset TERN_PANE TERN_PANE_SOCKET TERN_WINDOW_KEY TERN_WINDOW_SOCKET

          export PATH="${config.environment.systemPath}"
          export MATRIX_HOMESERVER=https://agents.enzim.ee
          export MATRIX_DM_AUTO_THREAD=true
          # Added with `security add-generic-password -s hermes-matrix -a hermes -w`
          MATRIX_ACCESS_TOKEN=$(/usr/bin/security find-generic-password -s hermes-matrix -w || true)
          if [[ ! $MATRIX_ACCESS_TOKEN ]]; then
            # Looking up my username fails too if Tern is cut off from my login session
            for _ in 1 2 3; do
              sleep 2
              /usr/bin/id -P > /dev/null && exit 1
            done
            # Tells `hermes-start`, which checks that it works outside Tern
            exit 67
          fi
          export MATRIX_ACCESS_TOKEN

          # The Webapp's login. `hermes webapp password` can't change it, as that saves to config.yaml, which
          # these override. Without it, only the Webapp stays off
          export HERMES_DASHBOARD_BASIC_AUTH_USERNAME=${config.system.primaryUser}
          HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH=$(/usr/bin/security find-generic-password -s hermes-webapp-password-hash -w || true)
          HERMES_DASHBOARD_BASIC_AUTH_SECRET=$(/usr/bin/security find-generic-password -s hermes-webapp-secret -w || true)
          export HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH HERMES_DASHBOARD_BASIC_AUTH_SECRET

          # `hermes` starts a gateway without Matrix if it can't find one, which this replaces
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
        agent.reasoning_effort = "high";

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

        plugins.enabled = [
          "omp-agents"
          "approval-risks"
        ];
        plugins.entries.omp-agents.allow_gateway_injection = true;
        # Opus refuses to rate a lot of the riskier commands
        auxiliary.approval_risk = {
          provider = "claude-subscription-directsdk-experimental";
          model = "sonnet";
        };
        skills.disabled = [
          "claude-code"
          "codex"
        ];

        matrix.catch_up_window_seconds = 86400;
        matrix.master_keys = masterKeys;
        cron.delivery.mirror_role = "assistant";

        # How long its questions wait for my answer, which is 90 seconds by default
        agent.clarify_timeout = 3600;
        # The same for its approval requests, which are denied after 5 minutes by default
        approvals.timeout = 3600;

        approvals.mode = "smart";
      };

      # Overrides `~/.hermes/.env`, except between a change to these in that file and Hermes's next turn.
      # `matrix.master_keys` still applies then, and turns on encryption as well
      environment.etc."hermes/.env".text = lib.generators.toKeyValue { } {
        MATRIX_ALLOWED_USERS = lib.concatStringsSep "," (lib.attrNames masterKeys);
        MATRIX_E2EE_MODE = "required";
        # Otherwise the plugin for Claude runs `claude update`, but Claude Code comes from Nix
        DISABLE_AUTOUPDATER = 1;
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
          # The session stays when its last tab closes. If neither opens, launchd would try again every
          # 10 seconds, and `exec` lets it stop this straight away
          block=$(open tab || open session) || exec sleep 300
          pid=$(tab process --json | jq '.child.pid // empty')
          echo "$window:$block:$pid" > "$state"

          # Hermes is a child of Tern, so its parent becomes launchd if Tern crashes
          while [[ ! $stopping ]]; do
            # Also ends when Tern updates itself, which leaves programs running
            tab wait --until exit &
            wait $!
            status=$?
            sleep 1
            running && (($(ps -o ppid= -p "$pid") > 1)) || break
          done

          restarted=~/.local/state/hermes-tern-restarted
          # Has the time I logged in, in UTC so that it stays the same when my timezone changes
          login=$(TZ=UTC who | grep console)
          if [[ $stopping ]]; then
            stop
            close
          # Tern can outlive the login session it was started in, and only a new daemon fixes that. At
          # most once per login, as it ends what's running in Tern
          elif ((status == 67)) && /usr/bin/id -P > /dev/null &&
            [[ $login && $(< "$restarted") != "$login" ]] && echo "$login" > "$restarted"; then
            # Sent by Hermes once it's back, as `hermes send` doesn't encrypt. The script has to be a real
            # file, as Hermes refuses symlinks out of that folder. Together, the time limits have to stay
            # under `ExitTimeOut`
            ${timeout} -s KILL 20 "$tern" daemon stop &&
              echo "echo 'I restarted Tern, as it was cut off from your login session and the Keychain. Its shells and omp sessions reopen, but whatever was running in them has stopped.'" > ~/.hermes/scripts/tern-restarted.sh &&
              ${timeout} -s KILL 30 ${lib.getExe pkgs.hermes-agent} cron create "in 1m" --name "Tern was restarted" \
                --catch-up on --no-agent --script tern-restarted.sh --deliver matrix --no-wrap-response
          # It couldn't start
          elif ! running && ((SECONDS < 30)); then
            exec sleep 300
          fi
        '';
        serviceConfig.RunAtLoad = true;
        serviceConfig.KeepAlive = true;
        # The most launchd allows, as Hermes finishes scheduled jobs before it stops
        serviceConfig.ExitTimeOut = 60;
      };
    };
}
