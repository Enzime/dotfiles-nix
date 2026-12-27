{ self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    {
      packages.github-actions-nix-config = pkgs.writeTextFile {
        name = "github-actions-nix.conf";
        text =
          let
            cfg = self.nixosConfigurations.gaia.config.nix.settings;
            # GitHub's builds are meant to be independent of Clan's
            substituters = lib.filter (value: !lib.hasInfix "clan.lol" value) cfg.substituters;
          in
          ''
            substituters = ${toString substituters}
            trusted-public-keys = ${toString cfg.trusted-public-keys}
          ''
          # Nix doesn't sandbox builds on macOS by default
          + lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
            sandbox = relaxed
          '';
      };
    };
}
