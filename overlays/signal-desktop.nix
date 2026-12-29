self: super: {
  # Unticking "Automatically download updates" makes Signal expire 30 days after
  # the upstream release instead of 60, even though nixpkgs disables the updater
  #
  # Ignore the setting for the expiration and hide the checkbox
  #
  # Only on macOS: Linux doesn't show the checkbox
  signal-desktop =
    if !super.stdenv.hostPlatform.isDarwin then
      super.signal-desktop
    else
      super.signal-desktop.overrideAttrs (old: {
        patches =
          # Changes the same lines as the patch below
          builtins.filter (patch: baseNameOf patch != "force-60-days-expiration.patch") old.patches ++ [
            (super.fetchpatch {
              name = "signal-desktop-ignore-auto-download-update-setting.patch";
              url = "https://github.com/DenaturedEnzime/Signal-Desktop/commit/58a958abe680a043a96057ce818e275bee1e7414.patch";
              hash = "sha256-BbQH5CJCK+oUea658ZB2Cmlq43A/gtunaVHi7QJcLTA=";
            })
          ];
      });
}
