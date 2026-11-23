self: super: {
  # nixpkgs' `actool` (a reimplementation of Apple's) renders Icon Composer
  # (`.icon`) app icons gray or without their glyph, so apps built with
  # electron-builder >= 26.11 (Signal, feishin, pear-desktop) show a blank icon
  #
  # Only on macOS: Linux builds never use actool's output, but signal-desktop
  # depends on it everywhere, so patching it there would only stop
  # signal-desktop being substituted from the binary cache
  actool =
    if !super.stdenv.hostPlatform.isDarwin then
      super.actool
    else
      super.actool.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [
          (super.fetchpatch {
            url = "https://github.com/Enzime/actool/commit/02a181710226dadc525477c6940b42b8cfba652d.patch";
            hash = "sha256-Wg0dQ5dDK59jNwRc/gCBOBL6RLDWT2Bcgvji8VNCtvk=";
          })
          (super.fetchpatch {
            url = "https://github.com/Enzime/actool/commit/74a94465bb3eeb77af6e4feccecdd1f6b05437bd.patch";
            hash = "sha256-TL00r7Zq17mbcuhcu+6Pjojf0Pt8Kw8e/rgt3G+NU8E=";
          })
          (super.fetchpatch {
            url = "https://github.com/Enzime/actool/commit/e2c38da3213079d8bd358fa7b649d548948ee38a.patch";
            hash = "sha256-b1dBP/3N3ZQB+XcO6RAGLF8/0lUwVYBNnzQfe7D8x20=";
          })
        ];
      });
}
