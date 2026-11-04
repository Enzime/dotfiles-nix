self: super: {
  rectangle =
    assert !(super.lib.hasInfix "-target" super.rectangle.buildPhase);
    assert super.lib.hasInfix "commonSwiftFlags=(" super.rectangle.buildPhase;
    super.rectangle.overrideAttrs (old: {
      buildPhase =
        let
          inherit (super.stdenv.hostPlatform) darwinArch darwinMinVersion;
        in
        builtins.replaceStrings
          [ "commonSwiftFlags=(" ]
          [
            # Nixpkgs doesn't pass `-target` to `swiftc`, so it defaults to the build machine's macOS
            # version, builds from macOS 26 strongly link macOS 26 only SwiftUI symbols like
            # `_TagTraitWritingModifier` which makes Rectangle crash on launch on older versions of macOS
            "commonSwiftFlags=(-target ${darwinArch}-apple-macos${darwinMinVersion} "
          ]
          old.buildPhase;
    });
}
