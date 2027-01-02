{
  lib,
  stdenvNoCC,
  bun,
  python3,
}:

stdenvNoCC.mkDerivation {
  pname = "hermes-omp-agents";
  version = "1";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.difference ./. ./package.nix;
  };

  # With stand-ins for Hermes and omp
  doCheck = true;
  nativeCheckInputs = [
    bun
    python3
  ];
  checkPhase = ''
    runHook preCheck
    PYTHONDONTWRITEBYTECODE=1 python3 -m unittest test_agents
    bun test
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    rm test_agents.py agent.test.ts
    cp -r . $out
    runHook postInstall
  '';
}
