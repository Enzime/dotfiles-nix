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
              patches = (old.patches or [ ]) ++ [
                (prev.fetchpatch {
                  name = "matrix-verified-devices.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/38f296acb955320182894e07311dd94637097353.patch";
                  hash = "sha256-g70Lr2MV72Q6Lp/DXneZn5eeuWso/00LCaS1OZvud48=";
                })
                (prev.fetchpatch {
                  name = "matrix-typed-approvals.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/67000cdf5becf4daeb839901d8070a672ea4ebd1.patch";
                  hash = "sha256-/5YHaxQGKmiTx+nvSQjoz5VIcs5vMe0Z5H3I/TwZBpI=";
                })
                (prev.fetchpatch {
                  name = "matrix-pinned-identities.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/17eb767f6043d8b1d3240ab5423b69645283fdec.patch";
                  hash = "sha256-g0Oub9ppIUclyOe7H7jbJvq7VpG1YfgyP1E9lk/+BZQ=";
                })
                (prev.fetchpatch {
                  name = "matrix-dollars.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/a3f71c56f4064d6edad42918273b676b1ab3a9c5.patch";
                  hash = "sha256-E+pLZS1rxTu38i+a0VZEAkVup+GHEHi8TXr75Y/iV2Q=";
                })
                # https://github.com/NousResearch/hermes-agent/pull/110270
                (prev.fetchpatch {
                  name = "skills-writable.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/138ec08db4a0a280aaee2751783643d827348127.patch";
                  hash = "sha256-tFQ4FcZCqblQ1qAB3P2OR8R8O984VWlvYgvYHz6WvU4=";
                })
                (prev.fetchpatch {
                  name = "skills-update-read-only.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/c93e8de5f190e89f8844b131786732010e735936.patch";
                  hash = "sha256-fpzQK3bfrkcfcfLg2UfP7zedhW8Tu+tdkWl/uZN8Oec=";
                })
                # https://github.com/NousResearch/hermes-agent/pull/176887
                (prev.fetchpatch {
                  name = "kanban-comment-wakes.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/a94ddab43ab5cf45f91519fb279c2cee5048a90e.patch";
                  hash = "sha256-Ni/P2gfbij9NxIRqYrAqdHceYIvtV72nmrrqKYQO5vQ=";
                })
                (prev.fetchpatch {
                  name = "approval-explanation.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/884752b55633ce8288c9ee2104a96759683e94c9.patch";
                  hash = "sha256-Rt1cJ/lAP4hjkr+N9TSy+XBdlioWrW3uDgnJGqu6WuE=";
                })
                (prev.fetchpatch {
                  name = "approval-shows-everything.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/d718d4ddd75129cb843ae7eeb4f966b6074ddd9b.patch";
                  hash = "sha256-MjEI2h6MaVm1wCtnafR4YFqnvsZO3Smr3ZJu16ZJ9iE=";
                })
                (prev.fetchpatch {
                  name = "matrix-code-as-written.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/8349715976a9bfc7983dde8e0f4681e54d1ec9dc.patch";
                  hash = "sha256-f7+TwMv1oHwnexR0U4U7IEcxWrJ0CF+jkczVDA9W9U8=";
                })
                (prev.fetchpatch {
                  name = "approval-typed-fences.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/c35c94b36d1db65ba68e362915397c313c084347.patch";
                  hash = "sha256-7wqK7kzzs4fK6Y1Pp4AYiZf3TnuyndSsa1HaE2EJq9Q=";
                })
                (prev.fetchpatch {
                  name = "matrix-session-links.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/9623c020c9bf3e90711486c283b51185232e7663.patch";
                  hash = "sha256-KqU1/2zBRk6/I99eNOlkUryurxoJyOQCpk4nGoYRey8=";
                })
              ];

              postInstall = old.postInstall + ''
                chmod -R u+w $out/share/hermes/{locales,plugins}

                # The package copies these from the unpatched source, and they're the ones Hermes loads
                cp -r locales plugins $out/share/hermes

                # Hermes can only load its built-in plugins from a read-only folder
                cp -r ${hermes-official-plugins}/claude-subscription-directsdk \
                  $out/share/hermes/plugins/model-providers
                cp -r ${prev.callPackage ../../packages/hermes-omp-agents/package.nix { }} \
                  $out/share/hermes/plugins/omp-agents
                cp -r ${prev.callPackage ../../packages/hermes-approval-risks/package.nix { }} \
                  $out/share/hermes/plugins/approval-risks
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
