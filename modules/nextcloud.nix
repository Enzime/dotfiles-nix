{
  imports = [ "acme" ];

  nixosModule =
    {
      options,
      config,
      user,
      pkgs,
      lib,
      ...
    }:
    let
      hostname = "nextcloud.enzim.ee";
    in
    {
      imports = [
        {
          config = lib.optionalAttrs (options ? clan) {
            clan.core.vars.generators.acme-desec = {
              share = true;
              prompts.token.persist = true;
            };
          };
        }
      ];

      services.nextcloud.enable = true;
      services.nextcloud.package = pkgs.nextcloud35;
      services.nextcloud.hostName = hostname;
      services.nextcloud.settings.trusted_domains = [ "reflector.enzim.ee" ];
      services.nextcloud.https = true;

      services.nextcloud.config.dbtype = "sqlite";

      services.nginx.virtualHosts.${hostname} = {
        forceSSL = true;
        enableACME = true;
        # Tailnet-only, so HTTP-01 can't reach it
        acmeRoot = null;
      };

      security.acme.certs.${hostname} = {
        dnsProvider = "desec";
        # WORKAROUND: propagation takes a really long time with deSEC
        # https://talk.desec.io/t/global-record-propagation-issues/332
        environmentFile = pkgs.writeText "acme-desec-environment" ''
          DESEC_PROPAGATION_TIMEOUT=300
        '';
        credentialFiles = {
          DESEC_TOKEN_FILE = config.clan.core.vars.generators.acme-desec.files.token.path;
        };
      };

      users.users.${user}.extraGroups = [ "nextcloud" ];
    };
}
