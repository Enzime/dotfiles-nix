{
  imports = [ "acme" ];

  nixosModule =
    { config, ... }:
    let
      hostname = "reflector.enzim.ee";
      nextcloud = "nextcloud.enzim.ee";
    in
    {
      services.nginx.enable = true;
      services.nginx.recommendedTlsSettings = true;
      services.nginx.recommendedOptimisation = true;
      services.nginx.recommendedGzipSettings = true;

      # Forwards the Host header which is required for Nextcloud
      services.nginx.recommendedProxySettings = true;

      networking.firewall.allowedTCPPorts = [
        80
        443
      ];

      services.nginx.virtualHosts.${hostname} = {
        forceSSL = true;
        enableACME = true;
        locations = {
          "/".proxyPass = "https://${nextcloud}";
        };
      };

      # Otherwise nginx only looks up the address when it starts
      services.nginx.upstreams.${nextcloud} = {
        servers."${nextcloud}:443".resolve = true;
        # Required by `resolve`
        extraConfig = "zone nextcloud 64k;";
      };
      # systemd-resolved
      services.nginx.resolver.addresses = [ "127.0.0.53" ];

      services.nginx.clientMaxBodySize = config.services.nextcloud.maxUploadSize;
    };
}
