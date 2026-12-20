self: super: {
  # REMOVEME when hyperion is running macOS 26+
  raycast = super.raycast.overrideAttrs {
    version = "1.104.25";

    src = super.fetchurl {
      name = "Raycast.dmg";
      url = "https://releases.raycast.com/releases/1.104.25/download?build=arm";
      hash = "sha256-ly9t4hD/ys+h/u4JW4owx+65cukUyHb2XTfSGDVKcGc=";
    };

    # v1's DMG is HFS+, which 7-Zip unpacks under its volume name
    nativeBuildInputs = [ super.undmg ];
  };
}
