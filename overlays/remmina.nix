self: super: {
  remmina =
    if super.stdenv.hostPlatform.isDarwin then
      super.remmina.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [
          (super.fetchpatch {
            name = "fix-build-on-macos.patch";
            url = "https://gitlab.com/Enzime/Remmina/-/commit/06e622c7dcfcbc97b598f042181cb033c3023e78.patch";
            hash = "sha256-4+klBKSqXRVigQjyI5NYIYpAZK03pGtUYxufYB9pc4U=";
          })
        ];
      })
    else
      super.remmina;
}
