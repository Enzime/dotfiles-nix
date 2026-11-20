self: super: {
  gramps = super.gramps.overrideAttrs (old: {
    buildInputs = old.buildInputs ++ [ super.goocanvas_3 ];
    propagatedBuildInputs = (old.propagatedBuildInputs or [ ]) ++ [ super.graphviz ];

    # WORKAROUND: the test suite initialises AppKit which aborts with
    # `required built-in appearance SystemAppearance not found` on headless macOS builders
    doInstallCheck =
      assert super.stdenv.hostPlatform.isDarwin -> old.doInstallCheck;
      !super.stdenv.hostPlatform.isDarwin;
  });
}
