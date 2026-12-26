{ lib, stdenvNoCC }:

stdenvNoCC.mkDerivation {
  pname = "hermes-approval-risks";
  version = "1";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.difference ./. ./package.nix;
  };

  installPhase = ''
    runHook preInstall
    cp -r . $out
    runHook postInstall
  '';
}
