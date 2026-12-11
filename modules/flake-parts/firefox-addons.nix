{ inputs, ... }:

{
  flake = {
    overlays.firefox-addons =
      final: prev:
      let
        # We need to use their overlay directly instead of packages as it won't use
        # our config like allowing unfree packages
        addons = (inputs.firefox-addons.overlays.default final prev).firefox-addons;
      in
      {
        firefox-addons =
          addons
          // (
            let
              inherit (prev.lib) mapAttrs;
            in
            mapAttrs (
              name: addon: if addons ? ${name} then throw "firefox-addons.${name} already exists" else addon
            ) { }
          );
      };
  };
}
