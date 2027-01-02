self: super: {
  amphetamine =
    assert !super ? amphetamine;
    super.stdenvNoCC.mkDerivation (finalAttrs: {
      pname = "amphetamine";
      version = "5.3.3-alpha.1";

      src = super.fetchurl {
        url = "https://github.com/x74353/Amphetamine/releases/download/amphetamine-5-v${finalAttrs.version}/Amphetamine-${finalAttrs.version}.zip";
        hash = "sha256-ki+sCKearwpB9OCz9gYDOE44wxaKLvf1XjUJaiSK3UA=";
      };

      nativeBuildInputs = [ super._7zz ];

      sourceRoot = ".";

      # 7zz's hook leaves the AppleDouble files of a zip, which break the signature
      postUnpack = ''
        if [[ -z $(find . -name '._*' -print -delete) ]]; then
          echo "no ._* files left to delete, so remove this postUnpack" >&2
          exit 1
        fi
      '';

      # Changing the app would break its signature, which its permissions are tied to
      dontFixup = true;

      installPhase = ''
        runHook preInstall

        mkdir -p $out/Applications
        cp -R Amphetamine.app $out/Applications/

        runHook postInstall
      '';

      meta.platforms = super.lib.platforms.darwin;
    });
}
