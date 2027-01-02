{
  perSystem =
    { lib, pkgs, ... }:
    let
      # By lines, Git can drop a node that's still needed when both add one at the same spot. So
      # merge each of our inputs together with all of its own, and name their nodes like Nix does.
      mergeFlakeLock = pkgs.writeShellApplication {
        name = "merge-flake-lock";
        runtimeInputs = builtins.attrValues { inherit (pkgs) git jq; };
        text = ''
          base=$1 main=$2 staging=$3
          if merged=$(jq -s -S --indent 2 '
            def expand($nodes):
              . as $key | $nodes[$key] // error("flake.lock has no node \($key)")
              | .inputs[]? |= if type == "string" then expand($nodes | del(.[$key])) else . end;
            def write($name; $node):
              .nodes as $nodes
              | first($name, "\($name)_\(range(2; infinite))" | select($nodes[.] | not)) as $key
              | .nodes[$key] = $node
              | reduce ($node.inputs // {} | to_entries | sort_by(.key)[] | select(.value | type == "object")) as $input (.;
                  write($input.key; $input.value) | .nodes[$key].inputs[$input.key] = .key)
              | .key = $key;

            # jq skips empty files
            if map(.version) != [7, 7, 7] then error("expected three locks of version 7") else . end
            | map(.nodes as $nodes | .root | expand($nodes)) as [$base, $main, $staging]
            # If both changed an input main wins, as update-flake-inputs bumps it again
            | reduce ($base.inputs + $staging.inputs | keys[]) as $name ($main;
                if .inputs[$name] == $base.inputs[$name] then .inputs[$name] = $staging.inputs[$name] else . end)
            | del(.inputs[] | nulls) as $root
            | {} | write("root"; $root) | { nodes, root: "root", version: 7 }
          ' "$base" "$main" "$staging"); then
            echo "$merged" > "$main"
          else
            # One of them was broken already, so leave it to the PR for conflicts
            git merge-file "$main" "$base" "$staging" || true
            exit 1
          fi
        '';
      };
    in
    {
      packages.gitea-squash-next = pkgs.writeShellApplication {
        name = "gitea-squash-next";
        runtimeInputs = builtins.attrValues {
          inherit (pkgs)
            curl
            git
            gnugrep
            jq
            ;
        };
        text = ''
          git config user.name hyperbot
          git config user.email hyperbot@enzim.ee

          git fetch --prune origin
          staging=$(git rev-parse origin/next-staging)
          new=$staging
          conflict=""

          if ! git merge-base --is-ancestor origin/main "$staging"; then
            # main only has a squashed copy of what landed, so find the commit it came from
            # by its tree. Otherwise bumping a landed input again would conflict.
            base=$(git merge-base origin/main "$staging")
            base=$(grep -m1 -Fxf <(git log --format=%T "$base..origin/main") \
              <(git log --topo-order --ancestry-path --format=%T "$base..$staging") || echo "$base")

            git config merge.flake-lock.driver "${lib.getExe mergeFlakeLock} %O %A %B"
            echo "flake.lock merge=flake-lock" > .git/info/attributes

            tree=$(git merge-tree --write-tree --merge-base="$base" origin/main origin/next-staging) || {
              [ $? -eq 1 ] # Anything else isn't a conflict
              conflict=$tree
              tree="origin/main^{tree}"
            }
            # Not a rebase, so nothing disappears from next-staging and open PRs still apply
            new=$(git commit-tree "$tree" -p "$staging" -p origin/main -m "Merge main into next-staging")
          fi

          if git diff --quiet origin/main "$new"; then
            squashed=origin/main
          elif git merge-base --is-ancestor origin/main origin/next && git diff --quiet origin/next "$new"; then
            # GitHub builds next each time it changes
            squashed=origin/next
          else
            squashed=$(git commit-tree "$new^{tree}" -p origin/main -m "flake: bump inputs")
          fi
          refs=("$new:refs/heads/next-staging" "+$squashed:refs/heads/next")

          if [ -n "$conflict" ]; then
            # Everything that was waiting, with conflict markers
            branch=next-conflict-$(git rev-parse --short "$staging")
            # Before pushing, so nothing is moved if there's no API to open the PR with
            compare=$GITEA_URL/$GITEA_REPO/compare/next-staging...$branch
            waiting=$(git commit-tree "''${conflict%%$'\n'*}" -p "$new" -m "Changes that conflict with main")
            refs+=("$waiting:refs/heads/$branch")
          fi

          # The lease keeps this from undoing a reset, as next-staging's old commits contain main's
          if ! git push --atomic --force-with-lease="next-staging:$staging" origin "''${refs[@]}"; then
            # Fine if a PR merged in the meantime, as that has queued another run
            git fetch origin
            [ "$(git rev-parse origin/next-staging)" != "$staging" ]
            exit
          fi

          if [ -n "$conflict" ]; then
            echo "Conflicts with main, moved everything waiting on next-staging to $branch" >&2
            echo "If there's no link to a PR below, open it from $compare" >&2
            jq -n --arg head "$branch" --arg conflicts "''${conflict#*$'\n\n'}" '{
              $head,
              base: "next-staging",
              title: "Changes that conflict with main",
              body: "Everything that was waiting on `next-staging`, which has started over from `main`. Fix the conflicts, then merge. If `flake.lock` conflicts by then, keep `next-staging` for the inputs both changed.\n\n```\n\($conflicts)\n```"
            }' | curl -sS --fail-with-body -H "Authorization: token $GITEA_TOKEN" -H "Content-Type: application/json" \
              -d @- "$GITEA_URL/api/v1/repos/$GITEA_REPO/pulls" | jq -r '.html_url // .' >&2
            exit 1
          fi
        '';
      };

      packages.gitea-reset-next-staging = pkgs.writeShellApplication {
        name = "gitea-reset-next-staging";
        runtimeInputs = builtins.attrValues {
          inherit (pkgs)
            curl
            git
            gnugrep
            jq
            ;
        };
        text = ''
          git fetch --prune origin
          staging=$(git rev-parse origin/next-staging)

          if ! git diff --quiet origin/main "$staging"; then
            echo "Not resetting next-staging, as changes are waiting on it"
            exit 0
          fi

          if ! prs=$(curl -sS --fail-with-body -H "Authorization: token $GITEA_TOKEN" \
            "$GITEA_URL/api/v1/repos/$GITEA_REPO/pulls?state=open&base_branch=next-staging&limit=50"); then
            echo "Not resetting next-staging, as its open PRs can't be listed: $prs"
            exit 0
          fi

          # Any other PR would have to be rebased by hand, and a full page could be hiding one
          if ! jq -e 'length < 50 and all(.[]; .user.login == "hyperbot" and (.head.label | startswith("update-")))' <<< "$prs" > /dev/null; then
            echo "Not resetting next-staging, as PRs other than bumps are open"
            exit 0
          fi

          # The lease refuses this if a PR merged in the meantime
          result=$(git push --porcelain --force-with-lease="next-staging:$staging" origin origin/main:refs/heads/next-staging) || true
          echo "$result"
          # Only a missing permission needs fixing, the next run tries again after anything else
          if grep -qF "hook declined" <<< "$result"; then
            exit 1
          fi
        '';
      };
    };
}
