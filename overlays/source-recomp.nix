self: super: {
  source-recomp =
    assert !super ? source-recomp;
    let
      inherit (super) lib;

      # The mtld3d commit `setup.sh` pins (`MTLD3D_REV`), checked in `postPatch`
      mtld3dRev = "101f37d3d45c760e95e20176f758b9d309c23885";

      # The Metal renderer: mtld3d's Direct3D 9 on Metal, linked for a native
      # host (`native/`) instead of Wine, as `setup.sh` builds it with Cargo
      libd3d9metal = super.rustPlatform.buildRustPackage {
        pname = "libd3d9metal";
        version = "0.15.1-unstable-2026-10-30";
        src = super.fetchFromGitHub {
          owner = "kanapitsas";
          repo = "mtld3d";
          rev = mtld3dRev;
          hash = "sha256-9vvHLmqwF09lOzt5WZCniDnidZz3pTJ4OcH8wb2Lyr4=";
        };
        cargoRoot = "native";
        buildAndTestSubdir = "native";
        cargoHash = "sha256-5Pn5kQRyuSnHS8FezenkaGHkng3qZ3ewW7Zdg2ByJ+M=";
        # The profile upstream ships: fat LTO, no debug assertions
        cargoBuildType = "production";
        # snmalloc-sys builds snmalloc with CMake through the `cmake` crate
        nativeBuildInputs = [ super.cmake ];
        dontUseCmakeConfigure = true;
        # Build zstd from the crate's own copy, statically, as upstream does:
        # `tools/make_app.py` copies the dylib into the app as is, so it must
        # not link libraries from the Nix store
        preBuild = ''
          unset ZSTD_SYS_USE_PKG_CONFIG
        '';
        # The end-to-end test renders through Metal, which the sandbox lacks
        doCheck = false;
        # Only the dylib is used: `tools/make_app.py` copies it into the app
        postInstall = ''
          rm -f $out/lib/*.a
        '';
        meta = {
          description = "Direct3D 9 to Metal translation layer, linked for a native host";
          homepage = "https://github.com/kanapitsas/mtld3d/tree/feat/native-host";
          license = lib.licenses.zlib;
          platforms = [ "aarch64-darwin" ];
        };
      };

      # The SDL3 that nixpkgs' sdl2-compat (`SDL2`) loads; `tools/make_app.py`
      # copies it next to libSDL2 in the app
      sdl3 = super.sdl3.override { traySupport = false; };

      # The prefix `setup.sh` otherwise gets from Homebrew or downloads prebuilt
      # (`tools/build_host_deps.sh`): headers, libraries and a Fontconfig
      # configuration that `tools/make_app.py` copies into the app
      hostLibraries = super.runCommand "source-recomp-host-libraries" { } ''
        mkdir -p $out/include $out/lib $out/etc/fonts/conf.d
        ln -s ${super.SDL2.dev}/include/SDL2 $out/include/SDL2
        ln -s ${super.freetype.dev}/include/freetype2 $out/include/freetype2
        ln -s ${super.fontconfig.dev}/include/fontconfig $out/include/fontconfig
        # The SDK in nixpkgs has no libiconv, which the runtime links
        ln -s ${super.libiconv}/include/*.h $out/include/
        ln -s \
          ${super.SDL2}/lib/libSDL2*.dylib \
          ${sdl3.lib}/lib/libSDL3*.dylib \
          ${super.freetype}/lib/libfreetype*.dylib \
          ${super.fontconfig.lib}/lib/libfontconfig*.dylib \
          ${super.libiconv}/lib/*.dylib \
          $out/lib/

        # Fontconfig's own macOS defaults (as in the upstream bundle and
        # Homebrew) instead of nixpkgs' DejaVu-only ones, with its `conf.d`
        # copied, and found relative to `FONTCONFIG_PATH` (which the app's
        # launcher points at its copy)
        cp -L ${super.fontconfig.out}/etc/fonts/conf.d/*.conf $out/etc/fonts/conf.d/
        substitute ${super.fontconfig.out}/etc/fonts/fonts.conf $out/etc/fonts/fonts.conf \
          --replace-fail '<dir>${super.dejavu_fonts.minimal}</dir>' '${
            lib.concatMapStrings (dir: "<dir>${dir}</dir>") [
              "/System/Library/Fonts"
              "/Library/Fonts"
              "~/Library/Fonts"
              "/System/Library/Assets"
              "/System/Library/AssetsV2"
            ]
          }' \
          --replace-fail '<include ignore_missing="yes">/etc/fonts/conf.d</include>' \
            '<include ignore_missing="yes">conf.d</include>' \
          --replace-fail '<cachedir>/var/cache/fontconfig</cachedir>' ""
      '';

      # Valve's macOS libsteam_api.dylib, from the Steamworks.NET release
      # `setup.sh` downloads for Portal 2 (same SHA-256). Only Valve ships it,
      # as a binary
      steamApi = super.stdenvNoCC.mkDerivation (finalAttrs: {
        pname = "libsteam_api";
        version = "20.1.0";
        src = super.fetchurl {
          url = "https://github.com/rlabrecque/Steamworks.NET/releases/download/${finalAttrs.version}/Steamworks.NET_${finalAttrs.version}.unitypackage";
          hash = "sha256-O+eea99TyGIQJnvzn0Y2K7g5EwiWAGrsJjZMXvw34xQ=";
        };
        # A Unity package is a tarball of <guid>/{asset,pathname} entries
        unpackPhase = ''
          mkdir package
          tar -xzf $src -C package
        '';
        installPhase = ''
          for entry in package/*; do
            if [[ "$(head -1 "$entry/pathname" 2>/dev/null)" == */Plugins/steam_api.bundle/Contents/MacOS/libsteam_api.dylib ]]; then
              install -Dm755 "$entry/asset" $out/lib/libsteam_api.dylib
            fi
          done
          [ -f $out/lib/libsteam_api.dylib ]
        '';
        # Valve's signed binary, kept as is
        dontFixup = true;
        meta = {
          description = "Valve's Steamworks API library for macOS, as shipped by Steamworks.NET";
          homepage = "https://github.com/rlabrecque/Steamworks.NET";
          license = lib.licenses.unfree;
          platforms = lib.platforms.darwin;
          sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
        };
      });

      # Valve's files from the user's own copy of Portal 2, which only their
      # Steam account can download: added to this Mac's store by hand, never
      # fetched or substituted. Like everything built from them, they must
      # never reach a binary cache (see `portal2` below)
      steamFile =
        args:
        (super.requireFile (
          args
          // {
            meta = {
              license = lib.licenses.unfree;
              sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
            };
          }
        )).overrideAttrs
          { allowSubstitutes = false; };

      # Portal 2's Linux binaries: Steam depot 661, about 90 MB. Added without
      # executable bits, which the build doesn't need and Steam clients set
      # differently (Wine's Steam sets none)
      linuxDepot = steamFile {
        name = "portal2-linux-depot-661";
        hash = "sha256-ccH3tKUeW9TGKet3zae8btqqDC/GbhUNMmNllYc0ui4=";
        hashMode = "recursive";
        message = ''
          portal2-linux-depot-661 is Portal 2's Linux binaries (Steam depot 661), which
          only your Steam account can download. Open steam://open/console and type
            download_depot 620 661 8940703274703023246
          (the manifest pinned here), wait for "Depot download complete", then add the
          folder it names (.../steamapps/content/app_620/depot_661) without executable bits:
            cp -R <depot_661> /tmp/portal2-linux-depot-661
            find /tmp/portal2-linux-depot-661 -type f -exec chmod a-x {} +
            nix store add --mode nar /tmp/portal2-linux-depot-661
            rm -rf /tmp/portal2-linux-depot-661
          Another manifest has another hash: update it in overlays/source-recomp.nix.
        '';
      };

      # Files of the Portal 2 folder (the one with portal2/ and platform/)
      gameFile =
        {
          name,
          path,
          hash,
        }:
        steamFile {
          inherit name hash;
          message = ''
            ${name} is Portal 2's ${path}, which only your Steam account can download.
            Add it from your Portal 2 folder (the one with portal2/ and platform/):
              nix store add --mode flat --name ${name} "<Portal 2>/${path}"
            If a Steam update changes it, update its hash in overlays/source-recomp.nix.
          '';
        };
      # Windows audio plugins of Miles that the game loads from
      # `bin/linux32`: they are recompiled into the binary too
      milesPlugins =
        lib.mapAttrs
          (
            name: hash:
            gameFile {
              inherit name hash;
              path = "bin/linux32/${name}";
            }
          )
          {
            "binkawin.asi" = "sha256-USZ94B8tjd7px0oyz4NGNLwn9yvbmTQy92oMZp3JvJo=";
            "mssmp3.asi" = "sha256-2ywMfEntUdH2RrNRyejoWlifA4Ai8uS1Bew8q6zrOMY=";
            "mssvoice.asi" = "sha256-k1wAiIoa/VWtYDizeIDW87IMX16yTBU33rTtSw8uiJ0=";
          };
      icon = gameFile {
        name = "portal2-game.icns";
        path = "portal2/resource/game.icns";
        hash = "sha256-hIShlTRprUCpZRpDFO/wW2j0HDIe/ea6ECEuUb+hfMg=";
      };

      # `tools/make_app.py` signs ad hoc with `codesign --force -s - <path>`,
      # which is Apple's, outside the sandbox. The libraries it copies from
      # the store are read-only. A bundle whose executable is a script keeps
      # its signature in extended attributes, which the store drops: only
      # the Mach-O files inside are signed, which is what macOS checks
      codesign = super.writeShellScriptBin "codesign" ''
        target="''${@: -1}"
        [ -d "$target" ] && exit 0
        chmod u+w "$target"
        exec ${lib.getExe super.rcodesign} sign "$target"
      '';
    in
    super.stdenv.mkDerivation (finalAttrs: {
      pname = "source-recomp";
      version = "0.4.0-unstable-2026-11-30";

      src = super.fetchFromGitHub {
        owner = "kanapitsas";
        repo = "source-recomp";
        rev = "da561d8e85e4608b02a23982482a89af2061551f";
        hash = "sha256-CCYUqe22pzJgp7tDcdquVwaoke/kw8OGUpu9fpVS1f8=";
      };

      # The app's launcher runs Nix's Python instead of /usr/bin/python3 and,
      # being built in the store, finds the game folder at launch. The fetched
      # patches are fixes sent upstream: drop each once upstream merges it
      patches = [
        ./source-recomp/build-app-in-nix-store.patch
        # Don't shoot when a window switcher focuses the game
        (super.fetchpatch {
          name = "source-recomp-ignore-synthetic-clicks.patch";
          url = "https://github.com/Enzime/source-recomp/commit/e4f0b0b6e9c5d968f3dfea1eb6641959238356b8.patch";
          hash = "sha256-7sPljMuloo5sdOPTuPuXNqpCqFhTT+Tz8kZBfbICyfA=";
        })
      ];

      postPatch = ''
        grep -q 'MTLD3D_REV="${mtld3dRev}"' setup.sh || {
          echo "setup.sh pins another mtld3d commit than libd3d9metal's" >&2
          exit 1
        }
      '';

      # The flags upstream compiles with, which also builds with -Werror
      hardeningDisable = [ "all" ];
      dontConfigure = true;
      dontBuild = true;

      # Upstream's CI (`make check`) as far as the sandbox allows: the lifter
      # and Python tests, and the whole runtime compiled with Nix's clang and
      # linked into `build/abi-smoke`, which isn't run: its checks need a GPU
      # (OpenGL contexts, hidden windows). Without the tests of `setup.sh`,
      # which this package doesn't run and which call `xcode-select`
      doCheck = true;
      nativeCheckInputs = [
        super.python3
        super.cctools
      ];
      checkPhase = ''
        runHook preCheck
        P2_HOST_PREFIX=${hostLibraries} make -j$NIX_BUILD_CORES build/abi-smoke
        mv tests/test_setup_sh.py $NIX_BUILD_TOP/
        python3 -m unittest discover -s tests -p 'test_*.py'
        mv $NIX_BUILD_TOP/test_setup_sh.py tests/
        rm -rf build
        runHook postCheck
      '';

      installPhase = ''
        runHook preInstall
        mkdir -p $out/share
        cp -R . $out/share/source-recomp
        runHook postInstall
      '';

      passthru =
        let
          # Portal 2 Natif.app, recompiled from the user's own Linux depot.
          # Built and kept on this Mac only: its inputs can't be fetched or
          # substituted, and neither they nor anything built from them may be
          # pushed to a binary cache. Don't put it in a configuration CI
          # builds: CI pushes all it builds to the public enzime.cachix.org
          # (and can't build this anyway, lacking the Steam files). The game
          # data (12 GB) stays where Steam put it: the launcher finds it at
          # run time
          portal2Derivation =
            {
              description,
              mainProgram ? null,
              ...
            }@args:
            super.stdenv.mkDerivation (
              {
                inherit (finalAttrs) version;
                src = "${finalAttrs.finalPackage}/share/source-recomp";

                nativeBuildInputs = [
                  super.python3
                  super.cctools
                  codesign
                ];

                hardeningDisable = [ "all" ];
                dontConfigure = true;

                # Stand-in for the game folder, from which the build only
                # reads the Miles plugins and the icon, and what `setup.sh`
                # writes in `config/local.json`
                postPatch = ''
                  game=$NIX_BUILD_TOP/portal2-game
                  mkdir -p $game/bin/linux32 $game/portal2/resource
                  ${lib.concatStrings (
                    lib.mapAttrsToList (name: file: ''
                      ln -s ${file} $game/bin/linux32/${name}
                    '') milesPlugins
                  )}
                  ln -s ${icon} $game/portal2/resource/game.icns

                  cat > config/local.json <<EOF
                  {
                    "host_prefix": "${hostLibraries}",
                    "d3d9metal_dylib": "${libd3d9metal}/lib/libd3d9metal.dylib",
                    "game_root": "$game",
                    "linux_root": "${linuxDepot}",
                    "steam_api_dylib": "${steamApi}/lib/libsteam_api.dylib",
                    "steam_appid": 620,
                    "depot_id": 661
                  }
                  EOF
                '';

                # Nothing to gain from a binary cache, and nothing may come
                # from one
                preferLocalBuild = true;
                allowSubstitutes = false;

                meta = {
                  inherit description;
                  homepage = "https://github.com/kanapitsas/source-recomp";
                  # Valve's game, translated
                  license = lib.licenses.unfree;
                  platforms = [ "aarch64-darwin" ];
                  sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
                }
                // lib.optionalAttrs (mainProgram != null) { inherit mainProgram; };
              }
              // removeAttrs args [
                "description"
                "mainProgram"
              ]
            );
        in
        {
          inherit libd3d9metal hostLibraries steamApi;

          # The recompiled executable and the prepared modules it loads (the
          # half-hour step), apart from the app so that changing the app's
          # build doesn't recompile the game; only the app's build needs it
          portal2-native = portal2Derivation {
            pname = "portal2-native";
            inherit (finalAttrs) src patches;
            buildPhase = ''
              runHook preBuild
              python3 tools/gameprep.py --game portal2
              python3 tools/build_game.py --game portal2 --release --jobs $NIX_BUILD_CORES
              runHook postBuild
            '';
            installPhase = ''
              runHook preInstall
              mkdir -p $out
              cp build/portal2-native $out/
              cp -R build/game/prep $out/prep
              runHook postInstall
            '';
            dontFixup = true;
            description = "Portal 2 recompiled into a native Apple silicon executable from the user's own Linux binaries";
          };

          portal2 = portal2Derivation {
            pname = "portal2-natif";
            # The launcher runs the Python that runs `tools/make_app.py`: the
            # minimal one is enough and doesn't keep a compiler (1.3 GiB) alive
            nativeBuildInputs = [
              super.python3Minimal
              super.cctools
              codesign
            ];
            dontBuild = true;
            installPhase = ''
              runHook preInstall
              mkdir -p build/game
              cp ${finalAttrs.finalPackage.portal2-native}/portal2-native build/
              cp -R ${finalAttrs.finalPackage.portal2-native}/prep build/game/prep
              chmod -R u+w build
              # Without the Puzzle Maker's map compilers, which `setup.sh`
              # only builds when asked
              python3 tools/make_app.py --game portal2 --no-map-compiler --dest $out/Applications
              # The app's config snapshot only serves the language choice:
              # without the build-time paths (the stand-in game folder, the
              # libraries already copied into the app)
              python3 - "$out/Applications/Portal 2 Natif.app/Contents/Resources/local.json" <<'EOF'
              import json, sys
              with open(sys.argv[1]) as f:
                  config = json.load(f)
              for key in ("host_prefix", "d3d9metal_dylib", "steam_api_dylib", "game_root"):
                  config.pop(key)
              with open(sys.argv[1], "w") as f:
                  json.dump(config, f, indent=2)
              EOF

              # `nix run`: opens the app like the Finder does (so it gets its
              # bundle's name, icon and Dock entry) and waits for it to quit.
              # Arguments go to the game, after the app's own (-game portal2…)
              mkdir -p $out/bin
              cat > $out/bin/portal2-natif <<EOF
              #!${super.runtimeShell}
              exec /usr/bin/open -W -n "$out/Applications/Portal 2 Natif.app" --args "\$@"
              EOF
              chmod +x $out/bin/portal2-natif

              # Kept alive with the app, so that one GC root (or profile
              # entry) also keeps the half-hour recompile and Valve's files
              # it was built from, which no cache can give back
              mkdir -p $out/share/portal2-natif
              cat > $out/share/portal2-natif/build-inputs <<EOF
              ${finalAttrs.finalPackage.portal2-native}
              ${lib.concatMapStrings (file: "${file}\n") (lib.attrValues milesPlugins)}${icon}
              EOF
              runHook postInstall
            '';
            # The app is signed as `tools/make_app.py` left it
            dontFixup = true;
            description = "Portal 2 recompiled into a native Apple silicon app from the user's own Linux binaries";
            mainProgram = "portal2-natif";
          };
        };

      meta = {
        description = "Static recompiler of the Linux Source engine games (Portal 2, Half-Life 2, Portal) into native Apple silicon apps";
        homepage = "https://github.com/kanapitsas/source-recomp";
        license = lib.licenses.gpl3Only;
        platforms = [ "aarch64-darwin" ];
        sourceProvenance = [ lib.sourceTypes.fromSource ];
      };
    });
}
