self: super: {
  lan-mouse = super.lan-mouse.overrideAttrs (
    old:
    let
      patches = (old.patches or [ ]) ++ [
        # phi has no keyboard of its own, so the seat's keymap can be missing or another
        # client's minimal one, which disconnects Lan Mouse or leaves it typing nothing
        (super.fetchpatch {
          name = "wlroots-use-a-full-keymap-when-the-seat-has-none-or-an-incomplete-one.patch";
          url = "https://github.com/Enzime/lan-mouse/commit/665689968b7564b92973a0c9d3f9ec7580c5df4b.patch";
          hash = "sha256-G3ueF3V0wIbQEsP64C40+b8cH/0+SpUC/bNgQwMLQt8=";
        })
      ];
    in
    {
      inherit patches;
      # The keymap patch adds the xkbcommon crate
      cargoDeps = super.rustPlatform.fetchCargoVendor {
        inherit (old) src;
        inherit patches;
        hash = "sha256-iJzKIDjWbWU/1QJxXm2jHf7miB6iekesgSmgztOoLQ0=";
      };
      # The xkbcommon crate is only used on Linux
      buildInputs =
        old.buildInputs ++ super.lib.optionals super.stdenv.hostPlatform.isLinux [ super.libxkbcommon ];
    }
  );
}
