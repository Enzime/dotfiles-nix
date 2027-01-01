{
  homeModule =
    {
      config,
      inputs,
      lib,
      pkgs,
      ...
    }@args:
    {
      # `modules/hermes.nix` allows it on the system, but the standalone configuration has its own Nixpkgs
      nixpkgs = lib.mkIf (!args ? osConfig) {
        config.permittedInsecurePackages = builtins.attrValues {
          hermes-agent = "olm-3.2.16";
        };
      };

      home.packages = [
        (pkgs.callPackage ../packages/hermes-desktop/package.nix {
          # Built with the patched Hermes, as the one from `llm-agents` doesn't build with our Nixpkgs
          hermes-desktop =
            inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.hermes-desktop.override
              { inherit (pkgs) hermes-agent; };
          # The gateway from `modules/hermes.nix`
          gatewayUrl = "http://127.0.0.1:9120";
          stateDir = "${config.xdg.stateHome}/hermes-desktop";
        })
      ];
    };
}
