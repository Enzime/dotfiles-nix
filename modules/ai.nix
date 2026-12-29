{
  homeModule =
    {
      config,
      inputs,
      lib,
      pkgs,
      ...
    }:
    let
      claude-code =
        inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.claude-code.overrideAttrs
          (old: {
            doInstallCheck =
              assert pkgs.stdenv.hostPlatform.system == "aarch64-darwin" -> old.doInstallCheck;
              pkgs.stdenv.hostPlatform.isLinux;

            # WORKAROUND: https://github.com/anthropics/claude-code/issues/92278
            nativeBuildInputs =
              old.nativeBuildInputs
              ++ lib.optional pkgs.stdenv.hostPlatform.isDarwin pkgs.darwin.autoSignDarwinBinariesHook;

            postInstall =
              (old.postInstall or "")
              + lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
                # Both checks fail the build once upstream touches any of this,
                # so the workaround gets rechecked instead of silently living on.
                grep -qaF 'Managed settings document' $out/bin/claude || {
                  echo "claude-code: unreadable managed settings handling changed, recheck this workaround" >&2
                  exit 1
                }

                found=$(grep -oaF '/Library/Managed Preferences/' $out/bin/claude | wc -l)
                [ "$found" -eq 2 ] || {
                  echo "claude-code: expected 2 managed preferences paths, found $found" >&2
                  exit 1
                }

                sed -i 's|/Library/Managed Preferences/|/Library/Managed-Preferences/|g' $out/bin/claude
              '';
          });

      # REMOVEME together with `overlays/zig.nix`
      #
      # bun2nix builds one of its tools with Zig 0.15 from its own Nixpkgs input
      # even through its overlay, so evaluate its flake with our `pkgs` instead
      bun2nix =
        let
          upstream = inputs.llm-agents.inputs.bun2nix;
          flake = upstream // outputs // { inputs = flakeInputs; };
          flakeInputs = upstream.inputs // {
            nixpkgs = upstream.inputs.nixpkgs // {
              legacyPackages.${pkgs.stdenv.hostPlatform.system} = pkgs;
            };
          };
          outputs = (import "${upstream}/flake.nix").outputs (flakeInputs // { self = flake; });
        in
        flake.packages.${pkgs.stdenv.hostPlatform.system}.bun2nix;

      omp =
        (inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.omp.override {
          bun2nixLib = bun2nix;
        }).overrideAttrs
          (old: {
            doInstallCheck =
              assert pkgs.stdenv.hostPlatform.system == "aarch64-darwin" -> old.doInstallCheck;
              pkgs.stdenv.hostPlatform.isLinux;
          });

      ompConfig = (pkgs.formats.yaml { }).generate "omp-config.yml" {
        modelRoles.default = "anthropic/claude-opus-5-6:high";
        contextFiles.extra = [ "AGENTS.local.md" ];
        dev.autoqaConsent = "denied";
        setupVersion = 3;
        startup.setupWizard = false;
        # Nix updates omp
        startup.checkUpdate = false;
      };

      herdrAssets = "${pkgs.herdr.src}/src/integration/assets";

      herdr-claude-hook = pkgs.writeShellApplication {
        name = "herdr-claude-hook";
        runtimeInputs = [ pkgs.python3 ];
        text = ''
          exec sh ${herdrAssets}/claude/herdr-agent-state.sh "$@"
        '';
      };
    in
    {
      home.packages = builtins.attrValues {
        inherit (inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system})
          ccstatusline
          tuicr
          ;

        inherit (pkgs) herdr;

        inherit claude-code omp;
      };

      xdg.configFile."herdr/config.toml".text = ''
        onboarding = false

        [theme]
        auto_switch = true
        dark_name = "terminal"
        light_name = "terminal"

        [theme.custom.light]
        subtext0 = "#3f3f3f"
        overlay0 = "#6b6b6b"
        overlay1 = "#707070"
        surface0 = "#e8e8e8"
        surface1 = "#d0d0d0"
        active_row_bg = "#dcdcdc"
        selection_bg = "#c8c8c8"
      '';

      home.file.".omp/agent/extensions/herdr-omp-agent-state.ts".source =
        "${herdrAssets}/omp/herdr-agent-state.ts";

      home.file.".omp/agent/extensions/jj-workspace-guard.ts".source =
        pkgs.callPackage ../packages/omp-jj-workspace-guard/package.nix
          { inherit omp; };

      # Sticky so subagents follow it too; the guard extension enforces it for `edit` and `write`
      home.file.".omp/agent/RULES.md".text = ''
        - In a jj repo, make changes in a separate jj workspace, never the default one: reuse one already made for the task (`jj workspace list`), otherwise `jj git fetch` and `jj workspace add <path> --name <name> -r 'trunk()'` beside the repo's existing workspaces, then work there by absolute path.
      '';

      # Copied rather than linked, as omp locks and rewrites it when a setting
      # changes, like omp's own Home Manager module; such changes last until the
      # next switch
      home.activation.ompConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run mkdir -p "$HOME/.omp/agent"
        run install -m 600 ${ompConfig} "$HOME/.omp/agent/config.yml"
      '';

      home.file.".claude/hooks/herdr-agent-state.sh".source =
        "${herdrAssets}/claude/herdr-agent-state.sh";

      home.file.".claude/CLAUDE.md".source = ../files/CLAUDE.md;

      home.file.".claude/settings.json".text = lib.generators.toJSON { } {
        permissions = {
          allow = [ ];
          defaultMode = "default";
        };
        enabledPlugins = {
          "pyright-lsp@claude-plugins-official" = true;
        };
        alwaysThinkingEnabled = true;
        effortLevel = "high";
        cleanupPeriodDays = 99999;
        hooks = {
          SessionStart = [
            {
              matcher = "^(startup|resume|clear|compact|fork)$";
              hooks = [
                {
                  type = "command";
                  command = "${lib.getExe herdr-claude-hook} session";
                  timeout = 10;
                }
              ];
            }
          ];
          Stop = [
            {
              matcher = "";
              hooks = [
                {
                  type = "command";
                  command = lib.getExe (
                    pkgs.writeShellApplication {
                      name = "jj-status-hook";
                      runtimeInputs = [ config.programs.jujutsu.package ];
                      text = ''
                        if jj root &>/dev/null; then
                          jj status
                        fi
                      '';
                    }
                  );
                }
              ];
            }
          ];
        };
        statusLine = {
          type = "command";
          command = lib.getExe inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.ccstatusline;
          padding = 0;
        };
      };
    };
}
