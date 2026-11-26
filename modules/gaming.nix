{
  imports = [ "personal" ];

  nixosModule = {
    programs.steam.enable = true;
  };

  homeModule =
    { pkgs, lib, ... }:
    {
      home.packages = builtins.attrValues (
        lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
          inherit (pkgs) highball steam-bin;
        }
      );

      programs.lutris.enable = !pkgs.stdenv.hostPlatform.isDarwin;
      programs.prismlauncher.enable = true;
      # Auto-detect Java paths every launch
      programs.prismlauncher.settings.AutomaticJavaSwitch = true;

      preservation = {
        directories = [
          ".steam"
          ".local/share/steam"
          ".local/share/PrismLauncher"
          (lib.mkIf (!pkgs.stdenv.hostPlatform.isDarwin) ".local/share/lutris")
        ];
      };
    };
}
