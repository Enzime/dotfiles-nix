{ inputs, ... }:
{
  perSystem =
    { system, ... }:
    {
      _module.args.pkgs = import inputs.nixpkgs {
        inherit system;
        overlays = [
          (import ../../overlays/actionlint.nix)
          (import ../../overlays/terraform.nix)
        ];
      };
    };
}
