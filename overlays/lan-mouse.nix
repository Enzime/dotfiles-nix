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
          url = "https://github.com/Enzime/lan-mouse/commit/3d3471dff0f01155a5258f27ee928cea172e8580.patch";
          hash = "sha256-gYIu6uBmrYoQSoMXDohokjV36y1+MTT9OBvONGUOj78=";
        })
        # Scrolling from macOS comes out inverted on the other computer
        (super.fetchpatch {
          name = "macos-correct-scroll-direction-for-remote-clients.patch";
          url = "https://github.com/feschber/lan-mouse/commit/fb7a77a2a78d4eb3fc21a991c66c85aea561679f.patch";
          hash = "sha256-RNqVaXLBWsUawi/oMs6KAhIbfUAHxVvqWYiEnLu5yl8=";
        })
        (super.fetchpatch {
          name = "macos-respect-natural-scrolling.patch";
          url = "https://github.com/feschber/lan-mouse/commit/cf22560fad2eda18b7a3cba4d4e4e3be8cf83fe0.patch";
          hash = "sha256-GSEFf0PBAvU2PgwO0vJ0hOy9AAi8Q8pN/KBr3ppbAnw=";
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
          url = "https://github.com/Enzime/lan-mouse/commit/1fd2112f203cfa824c038eda37d7923a63eaee56.patch";
          hash = "sha256-Up0Bisc2xjSKDq4kTCrOEukltrs0VF6nR8f7BzoKAwE=";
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
