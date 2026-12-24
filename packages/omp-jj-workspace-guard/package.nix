{
  lib,
  stdenvNoCC,
  bun,
  omp,
}:

stdenvNoCC.mkDerivation {
  name = "jj-workspace-guard.ts";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./jj-workspace-guard.ts
      ./jj-workspace-guard.test.ts
    ];
  };

  # Without omp, which crashes in the macOS build sandbox: its extension API is
  # faked, but the reader the guard loads is the real one from omp's source
  doCheck = true;
  nativeCheckInputs = [ bun ];
  checkPhase = ''
    runHook preCheck
    mkdir -p node_modules/@oh-my-pi
    ln -s ${omp.src}/packages/utils node_modules/@oh-my-pi/pi-utils
    bun test
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    cp jj-workspace-guard.ts $out
    runHook postInstall
  '';
}
