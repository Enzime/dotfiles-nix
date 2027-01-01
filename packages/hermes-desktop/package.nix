{
  lib,
  stdenvNoCC,
  asar,
  coreutils,
  hermes-agent,
  hermes-desktop,
  jq,
  makeWrapper,
  nukeReferences,
  rcodesign,
  gatewayUrl,
  stateDir,
}:

# Hermes Desktop as a client of the gateway at `gatewayUrl`, without a Hermes of its own
stdenvNoCC.mkDerivation {
  pname = "hermes-desktop-client";
  inherit (hermes-desktop) version;

  dontUnpack = true;

  nativeBuildInputs = [
    asar
    jq
    makeWrapper
    nukeReferences
    rcodesign
  ];

  installPhase = ''
    runHook preInstall

    app=$out/Applications/Hermes.app
    resources=$app/Contents/Resources
    dist=$resources/app.asar.unpacked/dist
    mkdir -p $out/Applications
    cp -R ${hermes-desktop}/Applications/Hermes.app $app
    chmod -R u+w $app

    substitute ${./client.mjs} $resources/client.mjs \
      --subst-var-by stateDir ${lib.escapeShellArg stateDir} \
      --subst-var-by gatewayUrl ${lib.escapeShellArg gatewayUrl} \
      --subst-var-by false ${lib.getExe' coreutils "false"}
    # Outside `dist`, where Desktop only finds the files listed in `app.asar`
    sed -i '1i import "../../client.mjs";' $dist/electron-main.mjs

    # Leave out the Hermes it comes with, and the paths to it in the build information,
    # which nothing reads
    sed -i '/^process\.env\.HERMES_DESKTOP_HERMES /d' $dist/electron-main.mjs
    find $resources -name '*.json' -exec nuke-refs {} +
    grep -lZ pmRuntime: $dist/*.mjs | xargs -0 nuke-refs

    # A version that ignored `client.mjs` would use ~/.hermes
    asar extract-file $resources/app.asar package.json
    main=$(jq -r .main package.json)
    if [[ $main != dist/electron-main.mjs ]]; then
      echo "Desktop now starts from $main, which doesn't load client.mjs" >&2
      exit 1
    fi
    for variable in $(grep -oP '^process\.env\.\K\w+' $resources/client.mjs); do
      if ! grep -qw "$variable" $dist/*.mjs; then
        echo "Desktop no longer reads $variable, which client.mjs sets" >&2
        exit 1
      fi
    done

    # Keep those settings out of its terminals, where `hermes` would start a second gateway.
    # Also stop each notification from bouncing the Dock icon until Desktop is opened, which
    # https://github.com/NousResearch/hermes-agent/pull/173928 adds a setting for
    substituteInPlace $dist/electron-chunk-main-*.mjs \
      --replace-fail 'startsWith("npm_config_")' 'match(/^(HERMES_|npm_config_)/)' \
      --replace-fail '.flashFrame(!0)' '.flashFrame(!1)'

    # With the same identifier, `hermes://` links could open an unconfigured copy of
    # Desktop from the Nix store, which would use ~/.hermes
    substituteInPlace $app/Contents/Info.plist \
      --replace-fail '<string>com.nousresearch.hermes</string>' '<string>com.nousresearch.hermes.client</string>'

    # Only for Windows, and the package blows it up to 500 MB
    rm $resources/icon.ico

    makeWrapper $app/Contents/MacOS/Hermes $out/bin/hermes-desktop

    runHook postInstall
  '';

  # Last, as changing anything afterwards would break the signature
  postFixup = ''
    rcodesign sign $out/Applications/Hermes.app
  '';

  disallowedRequisites = [ hermes-agent.unwrapped ];

  meta = {
    inherit (hermes-desktop.meta) description homepage license;
    mainProgram = "hermes-desktop";
    platforms = [ "aarch64-darwin" ];
  };
}
