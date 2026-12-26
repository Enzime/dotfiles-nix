self: super: {
  # REMOVEME when https://github.com/NixOS/nixpkgs/pull/567008 reaches `nixpkgs-unstable`
  #
  # LLDB 23 always signs `lldb` on macOS using `xcrun codesign`, which isn't
  # available in the sandbox
  lldb =
    if !super.stdenv.hostPlatform.isDarwin then
      super.lldb
    else
      super.lldb.overrideAttrs (old: {
        nativeBuildInputs = old.nativeBuildInputs ++ [ super.darwin.sigtool ];
        cmakeFlags =
          assert !builtins.any (super.lib.hasInfix "CMAKE_CODESIGN") old.cmakeFlags;
          old.cmakeFlags ++ [ (super.lib.cmakeFeature "CMAKE_CODESIGN" "codesign") ];
      });
}
