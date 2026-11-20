self: super: {
  # REMOVEME when hyperion is running macOS 26+
  betterdisplay = super.betterdisplay.overrideAttrs {
    version = "4.3.7";

    src = super.fetchurl {
      url = "https://github.com/waydabber/BetterDisplay/releases/download/v4.3.7/BetterDisplay-v4.3.7.dmg";
      hash = "sha256-vjzi1XcCFW4SY+MgoYaOYxOBiniqGwua1K7ibW6ZmSg=";
    };
  };
}
