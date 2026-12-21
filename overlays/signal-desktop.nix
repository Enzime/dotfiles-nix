self: super: {
  # Unticking "Automatically download updates" makes Signal expire 30 days after
  # the upstream release instead of 90, even though nixpkgs disables the updater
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
          builtins.filter (patch: baseNameOf patch != "force-90-days-expiration.patch") old.patches ++ [
            (super.fetchpatch {
              name = "signal-desktop-ignore-auto-download-update-setting.patch";
              url = "https://github.com/DenaturedEnzime/Signal-Desktop/commit/ddd12347d3f58ba435821b48ab61d9beee92cbda.patch";
              hash = "sha256-jBOHVkrIR78hV6wa/uvbz6hmExaSO5Ow+wjtJ35YaWk=";
            })
          ];
      });
}
