self: super: {
  # Puts phi on the side of hyperion's desktop that has no Dell showing
  # hyperion, as told by display-follow's hooks, see modules/display-follow.nix
  lan-mouse-follow = super.writeShellApplication {
    name = "lan-mouse-follow";
    runtimeInputs = [
      self.lan-mouse
      self.flock
    ];
    text = ''
      # A file per Dell that display-follow turned off. Kept across reboots like
      # display-follow's own state, as it only runs hooks on changes
      state=''${XDG_STATE_HOME:-$HOME/.local/state}/lan-mouse-follow
      mkdir -p "$state"

      # Hooks run without waiting for each other, so one that read the state
      # before another changed it mustn't apply it after the other did
      exec {lock}>"$state/lock"
      flock "$lock"

      # Run with `left` or `right` by display-follow's hooks, and with no
      # arguments to reapply after Lan Mouse restarts
      if [[ $# -gt 0 ]]; then
        case $DISPLAY_FOLLOW_EVENT in
          away) touch "$state/$1" ;;
          # Also sent for a Dell that's gone. It counts as back, as nothing is
          # sent if it comes back showing hyperion
          back) rm -f "$state/$1" ;;
        esac
      fi

      # Client 0 is phi
      if [[ ! -e $state/left && ! -e $state/right ]]; then
        # phi has no screen to draw the cursor on or to leave it from, so entering
        # phi would trap the cursor there
        lan-mouse cli deactivate 0
        exit
      fi
      if [[ -e $state/left && ! -e $state/right ]]; then
        lan-mouse cli set-position 0 left
      elif [[ -e $state/right && ! -e $state/left ]]; then
        lan-mouse cli set-position 0 right
      fi
      # With both Dells showing phi there's no free side, so leave phi where it was
      lan-mouse cli activate 0
    '';
  };
}
