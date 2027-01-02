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
        # With every monitor unplugged or showing another input there is nothing to show
        # the cursor on, so report emulation as disabled and the Mac keeps its cursor
        (super.fetchpatch {
          name = "tell-peers-immediately-when-emulation-is-enabled-or-disabled.patch";
          url = "https://github.com/Enzime/lan-mouse/commit/b752bc724cf193f6db9c620ce6519b6509b17520.patch";
          hash = "sha256-0E/NUnv9c1Gg+gBUl/IzhTw+gjCZvmt9hBoTmcZiCS4=";
        })
        (super.fetchpatch {
          name = "wlroots-report-emulation-disabled-while-there-are-no-outputs.patch";
          url = "https://github.com/DenaturedEnzime/lan-mouse/commit/35cf797d108cc54a59c289e7f38213d271a459ff.patch";
          hash = "sha256-krmYyQJoAU490lIF1Ze296dcVdSR3i529UGwfPU42dw=";
        })
        # Lan Mouse only ever grows its display bounds, so once a display turns off
        # the edge facing phi can be out of the cursor's reach
        # https://github.com/feschber/lan-mouse/pull/487
        (super.fetchpatch {
          name = "macos-refresh-display-bounds-on-hotplug.patch";
          url = "https://github.com/feschber/lan-mouse/commit/65c4cd11b86859af317de95af3bda41791c8574a.patch";
          hash = "sha256-LRNnIqKPVj449K/dSp+2KJekqqgF/3EofQBtKX7b9Ig=";
        })
        # With both Dells showing phi, macOS keeps only a virtual stand-in display, so
        # a cursor coming back from phi would vanish. Keep it on phi instead, or pass
        # it on to a computer on the Mac's other side
        (super.fetchpatch {
          name = "macos-detect-stand-in-display.patch";
          url = "https://github.com/Enzime/lan-mouse/commit/28e5fb68ad2771e01c5c1cf08c7013dc74e0a29a.patch";
          hash = "sha256-lZKffFhpg0gXUo5q8bOEwcmxLAru7rOEGViuwKvf3tE=";
        })
        (super.fetchpatch {
          name = "keep-cursor-without-visible-display.patch";
          url = "https://github.com/DenaturedEnzime/lan-mouse/commit/04519e14bab1d2bedb392f4a2c6bbb38f8d2fbd3.patch";
          hash = "sha256-Pe5fdNMPr34Ct7LI4Zvwszpkk3lf2Rh/exyHgUjZD+o=";
        })
      ];
    in
    {
      inherit patches;
      # The keymap patch adds the xkbcommon crate
      cargoDeps = super.rustPlatform.fetchCargoVendor {
        inherit (old) src;
        inherit patches;
        hash = "sha256-c6+RbS9NitgOL6aJnWQRkZL3YoKp31Abs4ElB1SpSco=";
      };
      # The xkbcommon crate is only used on Linux
      buildInputs =
        old.buildInputs ++ super.lib.optionals super.stdenv.hostPlatform.isLinux [ super.libxkbcommon ];
    }
  );
}
