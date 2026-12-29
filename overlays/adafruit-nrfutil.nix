self: super: {
  # REMOVEME when Nixpkgs corrects the version, as `--replace-fail` then fails
  #
  # Upstream tagged 0.5.3.post17 without updating `version.py`, which fails
  # Nixpkgs' `pythonMetadataCheckPhase`
  adafruit-nrfutil = super.adafruit-nrfutil.overridePythonAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace nordicsemi/version.py \
        --replace-fail '"0.5.3.post16"' '"${old.version}"'
    '';
  });
}
