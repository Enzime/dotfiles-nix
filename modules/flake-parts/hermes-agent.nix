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
          rev = "1e834f0eec1106d19354d5f58a0e564854ecd73f";
          hash = "sha256-TqLkx5FvMDlC4n/n30luej5JFwS/xs7Fidxq5JI5f4Q=";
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
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/156ab390dd5973929eb757911b883243f867be90.patch";
                  hash = "sha256-HANDkbSZZmaSo3N8ebBAMJ71Z600Q9d5s/7AbyC12Vo=";
                })
                (prev.fetchpatch {
                  name = "matrix-code-as-written.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/a44cb6729a25cff5b1473cd9d7bb4287a80a604a.patch";
                  hash = "sha256-lMSiDBBhMX4/BPuBx7qaqcB9w+PIRB2AJ1oF9mXHpms=";
                })
                (prev.fetchpatch {
                  name = "approval-typed-fences.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/a52dad54d9b03ed346c3ba9e53c6e517bee7986b.patch";
                  hash = "sha256-BDTF5Sl461pboMvi/w+CCJeG7sLatk8zOM6SZSKnAFg=";
                })
                (prev.fetchpatch {
                  name = "matrix-session-links.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/45d8ddf436e8f105428c3acc8edd4e2f5918f01f.patch";
                  hash = "sha256-xCQkbM/O0L1AXlxn45QQODsrgkh2Tz7Xt4S8eiWKbuY=";
                })
                # REMOVEME when the iOS app supports `@session` links
                # https://github.com/NousResearch/hermes-agent/issues/175255
                (prev.fetchpatch {
                  name = "matrix-app-session-links.patch";
<<<<<<< origin/main
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/e71ffb3474798eb94116d3db7d8031b410707b2b.patch";
                  hash = "sha256-AAJFza9SeSARLF26Mei1+70Wq5oUCUl1WAR5U0QDFcU=";
=======
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/dba88c5519febdaaed6906e587418a1ed792ce22.patch";
                  hash = "sha256-UA8S4dToXcdQkHHBOTXh/4NuRqT+0E6JzcGopY3fEpg=";
>>>>>>> origin/next-staging
                })
                # https://github.com/NousResearch/hermes-agent/pull/174232
                (prev.fetchpatch {
                  name = "cron-assistant-role.patch";
                  url = "https://github.com/NousResearch/hermes-agent/commit/227fcd64414325133a971f46589d8fcd08013463.patch";
                  excludes = [
                    "apps/*"
                    "tests/*"
                  ];
                  hash = "sha256-QmpvXYxmjhAfIkXT7xrp563/ZGh32CS6hNBtbU3nTgA=";
                })
                (prev.fetchpatch {
                  name = "cron-assistant-note.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/a5dd0527dfcedc0f85a7a9f45ed7effaa6f47e12.patch";
                  excludes = [ "tests/*" ];
                  hash = "sha256-MYw+6Plz5ukyEyaX3AjulJ3AGauxQsAA4EWq7wcZOag=";
                })
                (prev.fetchpatch {
                  name = "cron-assistant-order.patch";
                  url = "https://github.com/DenaturedEnzime/hermes-agent/commit/a477e632ce65860461aab8383fcba084621f9ad4.patch";
                  excludes = [ "tests/*" ];
                  hash = "sha256-YQtTrki16JF6hlGYxUEaJAl5fznQ6tLzyahoy/5C/3o=";
                })
              ];

              # REMOVEME when `llm-agents` or Hermes allows httptools 0.9
              #
              # It only updates llhttp, and Nixpkgs' uvicorn already uses it
              pythonRelaxDeps =
                assert !builtins.elem "httptools" old.pythonRelaxDeps;
                old.pythonRelaxDeps ++ [ "httptools" ];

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

              # REMOVEME when `llm-agents` fixes the `pname` and Hermes its version, which
              # is still 1.0.6 in `pyproject.toml`. The hook fails once it matches.
              pname =
                assert old.pname == "hermes-agent-unwrapped";
                "hermes-agent";
              nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
                hermes-agent.unwrapped.python.pkgs.pyprojectVersionPatchHook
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
