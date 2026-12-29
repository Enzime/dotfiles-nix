{
  self,
  inputs,
  self-lib,
  ...
}:
{
  perSystem =
    { system, ... }:
    {
      _module.args.pkgs = import inputs.nixpkgs ({ inherit system; } // self-lib.nixpkgsArgs self);
    };
}
