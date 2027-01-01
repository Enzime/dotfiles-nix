{ self-lib, ... }:
let
  inherit (self-lib) modules;
in
{
  imports = map self-lib.mkConfiguration [
    {
      host = "hyperion";
      hostSuffix = "-macos";
      user = "enzime";
      system = "aarch64-darwin";
      modules = builtins.attrNames {
        inherit (modules)
          ai
          android
          display-follow
          gaming
          hermes
          hermes-desktop
          laptop
          lan-mouse
          personal
          phonetpm
          ;
      };
    }
    {
      host = "phi";
      hostSuffix = "-nixos";
      user = "enzime";
      system = "x86_64-linux";
      modules = builtins.attrNames {
        inherit (modules)
          android
          bluetooth
          ddc-hotplug
          deluge
          gaming
          gatus
          lan-mouse
          nextcloud
          personal
          printers
          restic
          samba
          scanners
          sway
          wireless
          virt-manager
          ;
      };
      tags = [ "wireless-personal" ];
    }
    {
      host = "sigma";
      user = "enzime";
      system = "x86_64-linux";
      modules = builtins.attrNames {
        inherit (modules)
          impermanence
          laptop
          personal
          restic
          sway
          ;
      };
      tags = [ "wireless-personal" ];
    }
    {
      host = "gaia";
      user = "enzime";
      system = "x86_64-linux";
      modules = builtins.attrNames {
        inherit (modules)
          hoopsnake
          impermanence
          monitoring
          reflector
          restic
          synapse
          vncserver
          website
          ;
      };
    }
  ];

  clan = {
    inventory.instances = {
      monitoring = {
        module = {
          name = "monitoring";
          input = "clan-core";
        };
        roles.server.machines.gaia.settings = {
          grafana.enable = true;
          host = "monitoring.enzim.ee";
          # Served by `modules/monitoring.nix`
          proxy.enable = false;
          proxy.useSSL = true;
        };
        roles.client.machines = {
          gaia = { };
          phi-nixos = { };
          sigma = { };
        };
        roles.client.settings.useSSL = true;
      };

      wifi = {
        roles.default.machines.phi-nixos.settings.networks = {
          home.autoConnect = false;
          hotspot.autoConnect = false;
          jaden.autoConnect = false;
        };
      };
    };
  };
}
