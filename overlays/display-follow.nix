self: super: {
  display-follow = super.stdenv.mkDerivation {
    pname = "display-follow";
    # No upstream tags, 0.2.0 is from `Version.swift`
    version = "0.2.0-unstable-2026-11-18";

    src = super.fetchFromGitHub {
      owner = "joaoestrela";
      repo = "mac-display-input-follow";
      rev = "e9251d49194a1553a8a66e6ea74dd098d538e6f3";
      hash = "sha256-joa4X3xrnhKgZU6ScMsAEKD/19+FwKKFQKxJvFC4dOg=";
    };

    nativeBuildInputs = [ super.swift ];

    doCheck = true;
    # The self-checks log through `ISO8601DateFormatter`, which segfaults
    # without the system's ICU data
    sandboxProfile = ''
      (allow file-read* (subpath "/usr/share/icu"))
    '';

    # `make install` also installs and starts upstream's launchd agent
    installPhase = ''
      runHook preInstall

      install -Dm755 .build/display-follow $out/bin/display-follow

      runHook postInstall
    '';

    meta = {
      description = "Turn off an external monitor in software while it shows another input";
      homepage = "https://github.com/joaoestrela/mac-display-input-follow";
      license = super.lib.licenses.mit;
      platforms = [ "aarch64-darwin" ];
      mainProgram = "display-follow";
    };
  };
}
