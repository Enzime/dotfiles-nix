{
  perSystem =
    { pkgs, ... }:
    {
      packages.gitea-squash-next = pkgs.writeShellApplication {
        name = "gitea-squash-next";
        runtimeInputs = [ pkgs.git ];
        text = ''
          git config user.name hyperbot
          git config user.email hyperbot@enzim.ee

          git fetch --prune origin

          for _ in 1 2 3; do
            # Empty if next doesn't exist yet
            NEXT_REF=$(git rev-parse --quiet --verify origin/next || true)

            if ! git merge-base --is-ancestor origin/main origin/next-staging; then
              echo "next-staging is behind main, waiting for rebase-next"
              exit 0
            elif [ -n "$NEXT_REF" ] && git merge-base --is-ancestor origin/main "$NEXT_REF" \
              && git diff --quiet "$NEXT_REF" origin/next-staging; then
              # GitHub builds next each time it changes
              echo "next already matches next-staging"
              exit 0
            elif git diff --quiet origin/main origin/next-staging; then
              echo "No tree differences between main and next-staging, resetting next to main"
              squashed=origin/main
            else
              # Squash all changes into a single commit on top of main
              squashed=$(git commit-tree "origin/next-staging^{tree}" -p origin/main -m "flake: bump inputs")
            fi

            git push --force-with-lease="next:$NEXT_REF" origin "$squashed:refs/heads/next" && exit 0

            # Only start over if next moved, such as when rebase-next resets it
            git fetch --prune origin
            if [ "$(git rev-parse --quiet --verify origin/next || true)" = "$NEXT_REF" ]; then
              echo "next hasn't moved, so the push failed for another reason" >&2
              exit 1
            fi
            echo "next moved in the meantime, starting over"
          done

          echo "next moved during every try, giving up" >&2
          exit 1
        '';
      };

      packages.gitea-rebase-next = pkgs.writeShellApplication {
        name = "gitea-rebase-next";
        runtimeInputs = builtins.attrValues {
          inherit (pkgs)
            curl
            jq
            git
            gnused
            gnugrep
            ;
        };
        text = ''
          git config user.name hyperbot
          git config user.email hyperbot@enzim.ee

          update_inputs() {
            curl -sS --fail-with-body -X POST \
              -H "Authorization: token $GITEA_TOKEN" \
              -H "Content-Type: application/json" \
              -d '{"ref":"main"}' \
              "$GITEA_URL/api/v1/repos/$GITEA_REPO/actions/workflows/update-flake-inputs.yml/dispatches"
          }

          # Refuses to change anything if a PR merged into next-staging in the meantime
          reset_to_main() {
            git push --atomic --force-with-lease="next-staging:$STAGING_REF" origin \
              origin/main:refs/heads/next-staging +origin/main:refs/heads/next
          }

          git fetch origin

          # Save the current next-staging ref before resetting, empty if it doesn't exist yet
          STAGING_REF=$(git rev-parse --quiet --verify origin/next-staging || true)

          # Check if next-staging has any commits beyond main
          if [ -z "$STAGING_REF" ] || [ "$(git rev-list --count "origin/main..$STAGING_REF")" -eq 0 ]; then
            echo "next-staging has no commits beyond main, resetting to main"
            reset_to_main
            exit 0
          fi

          # main only has a squashed copy of what landed, so find the commit it came from
          # by its tree. Otherwise bumping a landed input again would conflict.
          base=$(git merge-base origin/main "$STAGING_REF")
          base=$(grep -m1 -Fxf <(git log --format=%T "$base..origin/main") \
            <(git log --topo-order --format=%T "$base..$STAGING_REF") || echo "$base")

          # Close stale update-* PRs targeting next-staging. We're about to force-reset
          # it, putting them in conflict with what we're rebasing forward.
          # update-flake-inputs will recreate fresh PRs against the new next-staging.
          curl -s \
            -H "Authorization: token $GITEA_TOKEN" \
            "$GITEA_URL/api/v1/repos/$GITEA_REPO/pulls?state=open&base_branch=next-staging" \
            | jq -r '.[] | select(.head.ref | startswith("update-")) | .number' \
            | while read -r PR_NUM; do
              echo "Closing stale update-* PR #$PR_NUM"
              curl -s -X PATCH \
                -H "Authorization: token $GITEA_TOKEN" \
                -H "Content-Type: application/json" \
                -d '{"state":"closed"}' \
                "$GITEA_URL/api/v1/repos/$GITEA_REPO/pulls/$PR_NUM" > /dev/null
            done

          reset_to_main

          # Reapply what main doesn't have yet
          if ! tree=$(git merge-tree --write-tree --merge-base="$base" origin/main "$STAGING_REF"); then
            echo "Merge conflict, next-staging has been reset to main (was $STAGING_REF)" >&2
            update_inputs
            exit 1
          fi
          if git diff --quiet origin/main "$tree"; then
            echo "Nothing left to reapply, next-staging has been reset to main"
            update_inputs
            exit 0
          fi
          rebased=$(git commit-tree "$tree" -p origin/main -m "flake: bump inputs")

          # Force push the rebase branch
          git push origin "$rebased:refs/heads/next-rebase" --force

          # Check for existing open PR from next-rebase to next-staging
          PR_NUMBER=$(curl -s \
            -H "Authorization: token $GITEA_TOKEN" \
            "$GITEA_URL/api/v1/repos/$GITEA_REPO/pulls?state=open&base_branch=next-staging" \
            | jq -r '[.[] | select(.head.ref == "next-rebase")] | .[0].number')

          if [ -z "$PR_NUMBER" ] || [ "$PR_NUMBER" = "null" ]; then
            PR_JSON=$(curl -sS -X POST \
              -H "Authorization: token $GITEA_TOKEN" \
              -H "Content-Type: application/json" \
              -d '{"head":"next-rebase","base":"next-staging","title":"flake: bump inputs"}' \
              "$GITEA_URL/api/v1/repos/$GITEA_REPO/pulls")

            PR_NUMBER=$(echo "$PR_JSON" | jq -r '.number // empty')
            if [ -z "$PR_NUMBER" ]; then
              echo "Failed to create PR: $PR_JSON" >&2
              exit 1
            fi

            echo "Created PR #$PR_NUMBER"
          else
            echo "Reusing existing PR #$PR_NUMBER"
          fi

          # Enable auto-merge. Retry on 405 "Please try again later" — Gitea
          # returns this while the mergeable status is recomputed after a
          # push. 409 means a schedule is already active (survives force-push,
          # since Gitea only clears it via explicit cancel), so treat as ok.
          for attempt in 1 2 3 4 5; do
            HTTP_BODY=$(curl -sS -w $'\n%{http_code}' -X POST \
              -H "Authorization: token $GITEA_TOKEN" \
              -H "Content-Type: application/json" \
              -d '{"merge_when_checks_succeed":true,"delete_branch_after_merge":true}' \
              "$GITEA_URL/api/v1/repos/$GITEA_REPO/pulls/$PR_NUMBER/merge")
            HTTP_CODE=$(printf '%s' "$HTTP_BODY" | tail -n1)
            BODY=$(printf '%s' "$HTTP_BODY" | sed '$d')

            case "$HTTP_CODE" in
              200|201)
                echo "Auto-merge enabled for PR #$PR_NUMBER"
                exit 0
                ;;
              409)
                echo "Auto-merge already scheduled for PR #$PR_NUMBER"
                exit 0
                ;;
              405)
                if echo "$BODY" | grep -q "Please try again later"; then
                  echo "Mergeable check not ready (attempt $attempt/5), retrying in 2s..."
                  sleep 2
                  continue
                fi
                ;;
            esac

            echo "Failed to enable auto-merge for PR #$PR_NUMBER: HTTP $HTTP_CODE $BODY" >&2
            exit 1
          done

          echo "Auto-merge not enabled for PR #$PR_NUMBER after 5 attempts" >&2
          exit 1
        '';
      };
    };
}
