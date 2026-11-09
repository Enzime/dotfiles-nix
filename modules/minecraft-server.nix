{
  nixosModule =
    { config, ... }:
    {
      services.minecraft-server.enable = true;
      services.minecraft-server.eula = true;
      # Only reachable over Tailscale since `tailscale0` is a trusted interface
      services.minecraft-server.openFirewall = false;

      services.minecraft-server.declarative = true;
      services.minecraft-server.serverProperties.white-list = false;

      preservation.preserveAt."/persist".directories = [
        {
          directory = config.services.minecraft-server.dataDir;
          user = "minecraft";
          group = "minecraft";
        }
      ];
    };
}
