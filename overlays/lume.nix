self: super: {
  # REMOVEME when Lume is packaged in Nixpkgs
  lume =
    assert !super ? lume;
    super.stdenvNoCC.mkDerivation (finalAttrs: {
      pname = "lume";
      version = "0.11.0";

      src = super.fetchurl {
        url = "https://github.com/trycua/cua/releases/download/lume-v${finalAttrs.version}/lume-${finalAttrs.version}-darwin-arm64.tar.gz";
        hash = "sha256-v8l89KWFtpJnR/1P1uT8enhDeFWm/XGAvxBR7I2kXZE=";
      };

      sourceRoot = ".";

      nativeBuildInputs = [ super.makeWrapper ];

      # The `com.apple.vm.networking` entitlement is only valid with upstream's
      # signature and provisioning profile, so the bundle must stay untouched
      dontFixup = true;

      installPhase = ''
        runHook preInstall

        # Lume is a CLI that's only bundled for its provisioning profile, so install
        # it to `share/lume` like upstream's `.pkg` (`/usr/local/share/lume/lume.app`)
        # instead of `Applications`, which would put it in Spotlight
        mkdir -p $out/share/lume
        cp -R lume.app $out/share/lume/

        # Stop `lume update --apply` from reinstalling Lume outside of Nix
        makeWrapper $out/share/lume/lume.app/Contents/MacOS/lume $out/bin/lume \
          --set-default LUME_UPDATE_CHECK 0

        runHook postInstall
      '';

      meta = {
        mainProgram = "lume";
        platforms = [ "aarch64-darwin" ];
      };
    });
}
