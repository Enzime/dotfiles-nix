{ inputs, ... }:

{
  flake = {
    overlays.hermes-agent =
      _: prev:
      let
        inherit (inputs.llm-agents.packages.${prev.stdenv.hostPlatform.system}) hermes-agent;

        hermes-official-plugins = prev.fetchFromGitHub {
          owner = "NousResearch";
          repo = "hermes-official-plugins";
          # The revision in Hermes's list of reviewed plugins
          rev = "f8af18119e300bcc4bc6afaa49058ece21fc52d2";
          hash = "sha256-V6LdAeAgj6EB5lCLenZ4pzUrlJnXBUJDvNTmzm4h33w=";
        };
      in
      {
        hermes-agent =
          (hermes-agent.override {
            hermes-agent-unwrapped = hermes-agent.unwrapped.overridePythonAttrs (old: {
              postInstall = old.postInstall + ''
                chmod -R u+w $out/share/hermes/plugins

                # Hermes can only load its built-in plugins from a read-only folder
                cp -r ${hermes-official-plugins}/claude-subscription-directsdk \
                  $out/share/hermes/plugins/model-providers
              '';
            });
          }).withPythonPackages
            (ps: [
              # WORKAROUND: the package only has Matrix support on Linux
              ps.aiohttp-socks
              ps.aiosqlite
              ps.asyncpg
              ps.base58
              ps.mautrix
              ps.pycryptodome
              (ps.python-olm.override { inherit (prev) olm; })
              ps.unpaddedbase64
            ]);
      };
  };
}
