{
  imports = [ "acme" ];

  nixosModule =
    { user, pkgs, ... }:
    let
      hostname = "nextcloud.enzim.ee";
    in
    {
      services.nextcloud.enable = true;
      services.nextcloud.package = pkgs.nextcloud33;
      services.nextcloud.hostName = hostname;
      services.nextcloud.settings.trusted_domains = [ "reflector.enzim.ee" ];
      services.nextcloud.https = true;

      services.nextcloud.config.dbtype = "sqlite";

      services.nginx.virtualHosts.${hostname} = {
        forceSSL = true;
        enableACME = true;
      };

      users.users.${user}.extraGroups = [ "nextcloud" ];
    };
}
