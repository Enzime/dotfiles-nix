let
  shared =
    { config, user, ... }:
    {
      home-manager.users.root.programs.git.enable = true;
      home-manager.users.root.programs.git.settings.safe.directory = "${
        config.users.users.${user}.home
      }/dotfiles";
    };
in
{
  nixosModule = shared;

  darwinModule = shared;

  homeModule =
    { inputs, pkgs, ... }:
    {
      home.packages = builtins.attrValues {
        inherit (pkgs) watchman;
        inherit (inputs.jjui.packages.${pkgs.stdenv.hostPlatform.system}) jjui;
      };

      programs.git = {
        enable = true;

        ignores = [
          "/worktrees"
          "/workspaces"
          "result*"
          ".DS_Store"
          ".claude"
          "/AGENTS.local.md"
        ];

        includes = [
          {
            condition = "gitdir:~/dotfiles/";
            contents.remote = {
              gitea.url = "clan:Enzime/hyperconfig";
              gitea.fetch = "+refs/heads/*:refs/remotes/gitea/*";
              github.url = "gh:Enzime/dotfiles-nix";
              github.fetch = "+refs/heads/*:refs/remotes/github/*";
            };
          }
        ];

        settings = {
          advice = {
            addIgnoredFile = false;
          };
          am = {
            threeWay = true;
          };
          core = {
            hooksPath = "~/.config/git/hooks";
          };
          diff = {
            colorMoved = "default";
          };
          fetch = {
            prune = true;
          };
          init = {
            defaultBranch = "main";
          };
          merge = {
            conflictStyle = "zdiff3";
          };
          pull = {
            ff = "only";
          };
          rebase = {
            autoStash = true;
            autoSquash = true;
          };
          url = {
            "https://github.com/" = {
              insteadOf = [
                "gh:"
                "ghro:"
              ];
            };
            "https://bitbucket.org/" = {
              insteadOf = [
                "bb:"
                "bbro:"
              ];
            };
            "https://git.clan.lol/" = {
              insteadOf = [
                "clan:"
                "clanro:"
              ];
            };
            "https://gitea.com/" = {
              insteadOf = [
                "gitea:"
                "gitearo:"
              ];
            };
            "https://git.geninf.io/" = {
              insteadOf = [
                "gen:"
                "genro:"
              ];
            };
            "https://gitlab.com/" = {
              insteadOf = [
                "gl:"
                "glro:"
              ];
            };

            "ssh://git@github.com/" = {
              insteadOf = "ghp:";
              pushInsteadOf = "gh:";
            };
            "ssh://git@bitbucket.org/" = {
              insteadOf = "bbp:";
              pushInsteadOf = "bb:";
            };
            "ssh://gitea@git.clan.lol/" = {
              insteadOf = "clanp:";
              pushInsteadOf = "clan:";
            };
            "ssh://git@gitea.com/" = {
              insteadOf = "giteap:";
              pushInsteadOf = "gitea:";
            };
            "ssh://gitea@git.geninf.io/" = {
              insteadOf = "genp:";
              pushInsteadOf = "gen:";
            };
            "ssh://git@gitlab.com/" = {
              insteadOf = "glp:";
              pushInsteadOf = "gl:";
            };

            "___PUSH_DISABLED___" = {
              pushInsteadOf = [
                "ghro:"
                "bbro:"
                "clanro:"
                "gitearo:"
                "genro:"
                "glro:"
              ];
            };
          };
          user = {
            name = "Michael Hoang";
            email = "enzime@users.noreply.github.com";
          };
        };
      };

      programs.zsh.shellAliases = {
        gai = "git add --interactive";
        gaf = "git add --force";
        gbc = "gbfm -c";
        gbC = "gbfm -C";
        gbu = "git branch --set-upstream-to";
        gbv = "git branch -vv";
        gca = "git commit --amend";
        gcf = "git commit --fixup";
        gco = "git checkout --patch";
        gcpa = "git cherry-pick --abort";
        gcpc = "git cherry-pick --continue";
        gC = "git checkout";
        gD = "git diff";
        gDs = "gD --cached";
        gf = "gfa --prune";
        gF = "git fetch";
        gln = "gl -n";
        gpx = "gp --delete";
        gRh = "git reset --hard";
        gRs = "git reset --soft";
        gRv = "gR -v";
        gs = "git status";
        gsc = "gfc --depth=1";
        gss = "git stash save -p";
        gsS = "git stash save --include-untracked";
        gS = "git show --stat --patch";
        gtx = "git tag --delete";
      };

      programs.jujutsu.enable = true;
      programs.jujutsu.settings = {
        user.name = "Michael Hoang";
        user.email = "enzime@users.noreply.github.com";

        fsmonitor.backend = "watchman";

        snapshot.auto-update-stale = true;

        templates.draft_commit_description = ''
          concat(
            builtin_draft_commit_description,
            "JJ:\nJJ: ignore-rest\n",
            diff.git(),
          )
        '';

        ui.default-command = "log";

        "--scope" = [
          {
            # The main workspace's path, so this also covers the other workspaces
            "--when".repositories = [ "~/dotfiles" ];

            # Fetching the agents' fork would abandon commits when a branch is deleted there.
            # Not just `hermes`, as jj warns if there's no remote with that exact name
            git.fetch = "* ~ hermes*";
            git.push = "gitea";

            # `next-staging` is where changes wait to land, and `update-*` are the update bot's,
            # so they're not worked on locally
            remotes.gitea.auto-track-bookmarks = "* ~ next-staging ~ update-*";
            remotes.github.auto-track-bookmarks = "* ~ next-staging ~ update-*";

            # `jj git clone` fails without a fallback, as `main@gitea` doesn't exist yet
            revset-aliases."trunk()" = "coalesce(present(main@gitea), root())";
          }
        ];
      };

      programs.delta.enable = true;
      programs.delta.enableGitIntegration = true;
    };
}
