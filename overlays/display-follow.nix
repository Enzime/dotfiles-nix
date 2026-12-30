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

    patches = [
      # Lets the last display turn off too, so both Dells can show other inputs
      (super.fetchpatch {
        name = "allow-turning-off-the-last-display.patch";
        url = "https://github.com/Enzime/mac-display-input-follow/commit/e30e51c7455c25ca10a98795de60b5759b237672.patch";
        hash = "sha256-SjKzoAQa911qB/IHUU93tmm3rLRI3ZfSX71GpV5cKGA=";
      })
      # Dells switched off with their button stay connected, which left windows
      # on a dark screen
      (super.fetchpatch {
        name = "treat-a-switched-off-monitor-as-away.patch";
        url = "https://github.com/DenaturedEnzime/mac-display-input-follow/commit/36c8a4cd37441871b627d1328963a55477c8ae15.patch";
        hash = "sha256-dy5pfLMooK4PSH9oPIODEEEsmwAz8BPqIQj5yw6epTQ=";
      })
      # Adds `manageBuiltin`
      (super.fetchpatch {
        name = "control-the-built-in-display.patch";
        url = "https://github.com/DenaturedEnzime/mac-display-input-follow/commit/69ce9987f1321499d11dd960efaf50dd6e828624.patch";
        hash = "sha256-SpfLfY3lDwl8wbGGOOg1sqoLAiXGL9wRD+mfaSM52Z4=";
      })
      # Dells showing phi came back on after a sleep, and turning displays on was
      # retried while they slept
      (super.fetchpatch {
        name = "leave-displays-off-through-sleep.patch";
        url = "https://github.com/DenaturedEnzime/mac-display-input-follow/compare/69ce9987f1321499d11dd960efaf50dd6e828624...ff348dc545b126da7ceaeab372b6811c5e44aefe.diff";
        hash = "sha256-90zBSWkfCYaic7ocd7NHu1dCL+YqHxFAhf8SR3s8qFE=";
      })
      # Unplugged Dells were retried about once a minute until plugged back in
      (super.fetchpatch {
        name = "stop-retrying-unplugged-monitors.patch";
        url = "https://github.com/DenaturedEnzime/mac-display-input-follow/compare/ff348dc545b126da7ceaeab372b6811c5e44aefe...508b4d075bb09d76928defaaef1bdda1ba2861bd.diff";
        hash = "sha256-p+dSm/B/i4bdCoGPlEhbbKdsC1D1baS4d/VpsDslBw4=";
      })
      # Turns the built-in screen on within seconds of both Dells being switched
      # off, and off sooner after one is switched on
      (super.fetchpatch {
        name = "react-faster-to-switched-off-monitors.patch";
        url = "https://github.com/DenaturedEnzime/mac-display-input-follow/compare/508b4d075bb09d76928defaaef1bdda1ba2861bd...455e703133dff4e4f20988589a681415528de19c.diff";
        hash = "sha256-JVVsHMOJMpUdLdiVM7sFbaM5DPPGAgicV9RYVpay++U=";
      })
      # Dells whose display doesn't come on, whatever macOS says, kept the
      # built-in screen off
      (super.fetchpatch {
        name = "dont-rely-on-displays-that-dont-come-on.patch";
        url = "https://github.com/DenaturedEnzime/mac-display-input-follow/compare/455e703133dff4e4f20988589a681415528de19c...ec1f4061ebec5f82d5a840958fb064593169bcb3.diff";
        hash = "sha256-7rxnKSXm0nK0CueXES5QgYmJH1u5x++g/cxKnEUBBZs=";
      })
    ];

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
