{
  imports = [ "acme" ];

  nixosModule = {
    services.nginx.enable = true;

    networking.firewall.allowedTCPPorts = [
      80
      443
    ];

    services.nginx.virtualHosts."enzim.ee" = {
      forceSSL = true;
      enableACME = true;
      locations."/".return = "302 https://github.com/Enzime";
    };
  };
}
