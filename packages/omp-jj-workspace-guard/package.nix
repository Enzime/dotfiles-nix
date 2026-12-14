{
  lib,
  stdenvNoCC,
  bun,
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

  # Without omp, with its extension API faked
  doCheck = true;
  nativeCheckInputs = [ bun ];
  checkPhase = ''
    runHook preCheck
    bun test
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    cp jj-workspace-guard.ts $out
    runHook postInstall
  '';
}
