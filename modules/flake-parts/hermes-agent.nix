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
          rev = "8fc7b928c80c1401b52ff7b0228e80e0437b05c0";
          hash = "sha256-khIS8y05MWulpusRXvIunYEIbAInSkF5N0oOixV0IBk=";
        };
      in
      {
        hermes-agent =
          (hermes-agent.override {
            hermes-agent-unwrapped = hermes-agent.unwrapped.overridePythonAttrs (old: {
              patches = (old.patches or [ ]) ++ [
                (prev.fetchpatch {
                  name = "matrix-verified-devices.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/8f24451e10e0f2e2a417189192cee42f0cec55fe.patch";
                  hash = "sha256-45hlA20aoarloxMH3n7oabR9XHiq/Jbp3xkDiNecXz8=";
                })
                (prev.fetchpatch {
                  name = "matrix-typed-approvals.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/67000cdf5becf4daeb839901d8070a672ea4ebd1.patch";
                  hash = "sha256-/5YHaxQGKmiTx+nvSQjoz5VIcs5vMe0Z5H3I/TwZBpI=";
                })
                (prev.fetchpatch {
                  name = "matrix-pinned-identities.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/ab3c32c9191913994d1145e7697536db5daf19fe.patch";
                  hash = "sha256-k66RrDDP8MWiGGJRv3GAYpi55XUx/AYk7ej3s2lEu/4=";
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
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/e1b5bbcaf40036ba1dad3ca4665d0b558d4e21a5.patch";
                  hash = "sha256-/CX8lmOoKGokXxHbV4NaDyKfRLAgmXk9ohmMhRzDhWI=";
                })
                (prev.fetchpatch {
                  name = "approval-explanation.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/b4408d1093703a1d037d5f3981a9cbf979c0756a.patch";
                  hash = "sha256-yWhx2NJNMBb3S102PxghHzLxBwHRJAOva4we+GH3/yw=";
                })
                (prev.fetchpatch {
                  name = "approval-shows-everything.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/7f659a89a426c8fc51594da40ce537022d0be983.patch";
                  hash = "sha256-N5raaMRV5wQzhIbnlEcvYy/ZJYK9nLKlYH/lsrCs4/s=";
                })
                (prev.fetchpatch {
                  name = "matrix-code-as-written.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/d988e341af87bc037c74cf5c13c53fcda313284c.patch";
                  hash = "sha256-80W2bVJu60yvh96NXbA2rF+OqzTWllZbJ+jG52FjV14=";
                })
                (prev.fetchpatch {
                  name = "approval-typed-fences.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/665e0a03ad04a5567e5f1f6553647364a8d27039.patch";
                  hash = "sha256-z4iI+z4CpJmYtqvpY5Sp0jxQSYlXIr/6GqRaSSWMc30=";
                })
                (prev.fetchpatch {
                  name = "matrix-session-links.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/e0ee187ee2a6c41406e18c283f773d5a867189cd.patch";
                  hash = "sha256-4UwohYgt/sBiqlVoA1D9pU9+S5K8z1b2usqoCDNTGig=";
                })
                # REMOVEME when the iOS app supports `@session` links
                # https://github.com/NousResearch/hermes-agent/issues/175255
                (prev.fetchpatch {
                  name = "matrix-app-session-links.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/c513d6f72f06b082dee6cba2f8af472d45b9790f.patch";
                  hash = "sha256-2z+AnHjVCZHkVDJ4koyuih+RRZM6podpqLph/c3prD8=";
                })
                # https://github.com/NousResearch/hermes-agent/pull/174232
                (prev.fetchpatch {
                  name = "cron-assistant-role.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/f0fb3ee047f7e2a54f7de31acedd7c342462aaa1.patch";
                  excludes = [
                    "apps/*"
                    "tests/*"
                  ];
                  hash = "sha256-mHxnh6S47FxY+E4J4UxMSxWaIwtUysnUS0EjN86NFa0=";
                })
                (prev.fetchpatch {
                  name = "cron-assistant-note.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/c2ce48d91aad7e984b05fe68e47dc74d84dc09d2.patch";
                  excludes = [ "tests/*" ];
                  hash = "sha256-KKdviiR7x+iTFg4a6tTwe7pw1O9alT1o2vIvjjc+1HM=";
                })
                (prev.fetchpatch {
                  name = "cron-assistant-order.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/c44b2876a58fc10175287246148f45f48a9169e8.patch";
                  excludes = [ "tests/*" ];
                  hash = "sha256-andYimhNJWD1lorVtJJ5QI78Ckwta0S4KgGPvZohO/Y=";
                })
              ];

              # REMOVEME when Nixpkgs updates Modal to 1.7, as the patch then stops applying
              optional-dependencies = old.optional-dependencies // {
                modal = map (
                  package:
                  package.overridePythonAttrs (old: {
                    patches = (old.patches or [ ]) ++ [
                      (prev.fetchpatch {
                        name = "modal-setuptools-84.patch";
                        url = "https://github.com/modal-labs/modal-client/commit/9b6a7a8cd2785f42edae1f2c7bd70887228d502d.patch";
                        relative = "py";
                        includes = [ "pyproject.toml" ];
                        hash = "sha256-BUAWKEowku01hacV3U6yBbls26pMi/xN3jS+0CKyiHk=";
                      })
                    ];
                  })
                ) old.optional-dependencies.modal;
              };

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
