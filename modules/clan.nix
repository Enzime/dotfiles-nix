let
  shared =
    {
      options,
      hostname,
      keys,
      lib,
      ...
    }:
    {
      imports = [
        {
          config = lib.optionalAttrs (options ? clan) {
            clan.core.networking.targetHost = "root@${hostname}";
          };
        }
      ];

      config = {
        programs.ssh.extraConfig = ''
          Host clan-tunnel
            Hostname clan.lol
            User tunnel

          Match exec "echo %h | grep -q '^fda9:b487:2919:3547:3699:93'"
            ProxyJump clan-tunnel
        '';

        programs.ssh.knownHosts = {
          "clan.lol".publicKey = keys.hosts.clan.web01;

          "build01.clan.lol" = {
            extraHostNames = [ "fda9:b487:2919:3547:3699:9336:90ec:cb59" ];
            publicKey = keys.hosts.clan.build01;
          };
        };
      };
    };
in
{
  nixosModule = shared;

  darwinModule = shared;
}
