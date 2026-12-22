self: super: {
  # REMOVEME when 1.167.1 reaches `nixpkgs-unstable`
  matrix-synapse-unwrapped =
    assert super.lib.versionOlder super.matrix-synapse-unwrapped.version "1.167.1";
    super.matrix-synapse-unwrapped.overrideAttrs (
      finalAttrs: old: {
        version = "1.167.1";

        src = old.src.override {
          rev = "v${finalAttrs.version}";
          hash = "sha256-Yg8vnWTrQAfDNTMPL74Gj7zbAEZFK3DT0GyqsZOrm/M=";
        };

        cargoDeps = super.rustPlatform.fetchCargoVendor {
          inherit (finalAttrs) pname version src;
          hash = "sha256-Za3ZuZ08GNLtFs7gcBIStIuOATmREPX5gl5id1w3px8=";
        };
      }
    );
}
