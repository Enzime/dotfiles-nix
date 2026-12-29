self: super: {
  # REMOVEME when Nixpkgs has a FreeRDP release with this, as the patch then stops applying
  #
  # Nixpkgs builds FreeRDP with the macOS 14.4 SDK, but its shadow server uses
  # `NSPasteboard.accessBehavior`, which was added in the 15.4 SDK
  #
  # Only on macOS: Linux builds don't use the SDK, so changing them would only
  # stop them being substituted from the binary cache
  freerdp =
    if !super.stdenv.hostPlatform.isDarwin then
      super.freerdp
    else
      super.freerdp.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [
          (super.fetchpatch {
            name = "mac-build-with-sdks-older-than-15.4.patch";
            url = "https://github.com/DenaturedEnzime/FreeRDP/commit/016bdc5e786b740001630cc4c61b319771599cef.patch";
            hash = "sha256-oP+zG59yVhHZzqrf173hL61rAt9/+AwJlFjNCj9T5a0=";
          })
        ];
      });
}
