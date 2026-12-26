self: super: {
  # REMOVEME when Nixpkgs fixes the `pname`
  #
  # `pythonMetadataCheckPhase` looks up the Python package by `pname`, and
  # upstream's is called `deluge` with or without the GTK interface
  deluge = super.deluge.overrideAttrs (old: {
    pname =
      assert old.pname == "deluge-gtk";
      "deluge";
  });
}
