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
          laptop
          lan-mouse
          personal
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
          lan-mouse
          minecraft-server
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
          reflector
          vncserver
          website
          ;
      };
    }
  ];

  clan = {
    inventory.instances = {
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
