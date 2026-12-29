self: super:
let
  # REMOVEME when updating Nixpkgs past df2d8721f4, which fixes Zig 0.15
  # and 0.16 on Darwin with Clang 23
  #
  # The C that Zig bootstraps from passes `uintptr_t *` as `uint64_t *`, which
  # Clang 23 rejects. On macOS they're distinct types of the same size, so it's
  # harmless. Zig 0.17 is unaffected.
  #
  # Only on macOS: Linux defines both as the same type
  allowMismatchedPointers =
    zig:
    if !super.stdenv.hostPlatform.isDarwin then
      zig
    else
      zig.overrideAttrs (old: {
        # Not `NIX_CFLAGS_COMPILE`, as Zig parses that itself
        cmakeFlags =
          assert !builtins.any (super.lib.hasInfix "CMAKE_C_FLAGS") old.cmakeFlags;
          old.cmakeFlags
          ++ [ (super.lib.cmakeFeature "CMAKE_C_FLAGS" "-Wno-error=incompatible-pointer-types") ];
      });
in
{
  zig_0_15 = allowMismatchedPointers super.zig_0_15;
  zig_0_16 = allowMismatchedPointers super.zig_0_16;
}
