let
  shared =
    {
      options,
      hostname,
      lib,
      ...
    }:
    {
      config = lib.optionalAttrs (options ? clan) {
        clan.core.networking.targetHost = "root@${hostname}";
      };
    };
in
{
  nixosModule = shared;

  darwinModule = shared;
}
