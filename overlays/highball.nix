self: super: {
  highball =
    assert !super ? highball;
    let
      inherit (super) lib;

      toPlist = lib.generators.toPlist { escape = true; };

      mingw = super.pkgsCross.mingw-ucrt-x86_64;

      # The commit the upstream release bundled
      highball-db = super.fetchFromGitHub {
        owner = "gauthierpiarrette";
        repo = "highball-db";
        rev = "2ec4dcda745dde58abf7ee7bd08d585c60d8f175";
        hash = "sha256-XMksB1N5rsywBtqNB8721uTIdrSEeSNKga/UhOpBKhA=";
      };

      # macOS attributes Wine's microphone use to its parent, Highball
      entitlements = super.writeText "highball-entitlements.plist" (toPlist {
        "com.apple.security.device.audio-input" = true;
      });

      # Nixpkgs strips SQLite from the SDK, taking its `SQLite3` module with it
      sqlite-swift-module = super.writeTextDir "include/module.modulemap" ''
        module SQLite3 [system] {
          header "${super.sqlite.dev}/include/sqlite3.h"
          link "sqlite3"
          export *
        }
      '';
    in
    super.stdenv.mkDerivation (
      finalAttrs:
      let
        # Upstream's Info.plist without the Sparkle keys
        infoPlist = toPlist {
          CFBundleExecutable = "Highball";
          CFBundleIdentifier = "app.highball.Highball";
          CFBundleName = "Highball";
          CFBundleDisplayName = "Highball";
          CFBundlePackageType = "APPL";
          CFBundleShortVersionString = finalAttrs.version;
          CFBundleVersion = finalAttrs.version;
          CFBundleIconFile = "AppIcon";
          CFBundleIconName = "AppIcon";
          LSMinimumSystemVersion = "14.0";
          NSHighResolutionCapable = true;
          NSHumanReadableCopyright = "GPL-3.0 — no paid tier, ever.";
          CFBundleURLTypes = [
            {
              CFBundleURLName = "Highball play link";
              CFBundleURLSchemes = [ "highball" ];
            }
          ];
          CFBundleDocumentTypes = [
            {
              CFBundleTypeName = "Windows program";
              CFBundleTypeRole = "Viewer";
              LSHandlerRank = "Default";
              LSItemContentTypes = [ "com.microsoft.windows-executable" ];
            }
            {
              CFBundleTypeName = "Windows installer or batch file";
              CFBundleTypeRole = "Viewer";
              LSHandlerRank = "Alternate";
              CFBundleTypeExtensions = [
                "msi"
                "bat"
              ];
            }
          ];
          NSLocalNetworkUsageDescription = "Steam and some games look for other players and devices on your network. macOS asks the first time one does.";
          NSMicrophoneUsageDescription = "Windows games and apps running in a bottle need the microphone for voice chat and recording. macOS asks the first time one uses it.";
        };

        # Built like `spike/epic-stub/build.sh` and `spike/discord-bridge/build.sh`
        windowsHelpers = mingw.stdenv.mkDerivation {
          pname = "highball-windows-helpers";
          inherit (finalAttrs) version src;

          buildPhase = ''
            runHook preBuild

            $CC -O2 -s -municode -mwindows -static \
              -o EpicGamesLauncher.exe spike/epic-stub/EpicGamesLauncher.c
            $CC -O2 -Wall -Wextra -Werror -static -s \
              -o highball-discord-bridge.exe spike/discord-bridge/main.c -lws2_32

            runHook postBuild
          '';

          installPhase = ''
            runHook preInstall
            install -Dm644 -t $out *.exe
            runHook postInstall
          '';
        };
      in
      {
        pname = "highball";
        version = "0.10.29";

        src = super.fetchFromGitHub {
          owner = "gauthierpiarrette";
          repo = "highball";
          tag = "v${finalAttrs.version}";
          hash = "sha256-p+Z9lEYAZrdLxTjXaXJkmDvc90a2xTN1d6qjZcvmUbo=";
        };

        swiftpmDeps = super.fetchSwiftPMDeps {
          inherit (finalAttrs) pname version src;
          # Sparkle is a prebuilt binary target, which `fetchSwiftPMDeps`
          # doesn't fetch. It's stubbed out below anyway. `originHash` would
          # change the hash whenever the manifest's dependencies change.
          postPatch = ''
            jq 'del(.originHash, (.pins[] | select(.identity == "sparkle")))' \
              Package.resolved > Package.resolved~
            mv Package.resolved~ Package.resolved
          '';
          hash = "sha256-mLYLLWYL1pevlWCkA+TVWtOmHNhehhutqkybsStevcE=";
        };

        nativeBuildInputs = [
          super.swift
          super.swiftpm
          self.actool
          super.rcodesign
          super.unzip
        ];

        buildInputs = [
          super.sqlite
          sqlite-swift-module
          # Stands in for Xcode's SwiftUI macro plugin (`@State` is a macro)
          super.open-apple-macros
        ];

        # Sparkle only ships prebuilt and would update Highball behind Nix's
        # back, so it's stubbed out. Before `swiftpmUnpackDeps` records local
        # packages.
        postUnpack = ''
          cp -R ${../files/highball-sparkle} $sourceRoot/Sparkle
          substituteInPlace $sourceRoot/Package.swift \
            --replace-fail \
              '.package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0")' \
              '.package(path: "Sparkle")'
        '';

        swiftpmFlags = [
          "--product"
          "HighballApp"
        ];

        # Follows `Scripts/make-app.sh`
        installPhase = ''
          runHook preInstall

          app=$out/Applications/Highball.app
          resources=$app/Contents/Resources
          mkdir -p $app/Contents/MacOS $resources/{engines,tools,db-games}

          cp "$(swiftpmBinPath)/HighballApp" $app/Contents/MacOS/Highball

          cp spike/engine-manifest.json spike/d3dmetal-license.txt $resources
          cp spike/engines/*.json $resources/engines

          cp ${super.cabextract}/bin/cabextract $resources/tools/cabextract
          tar -xzOf ${super.cabextract.src} cabextract-${super.cabextract.version}/COPYING \
            > $resources/tools/cabextract.LICENSE
          cp spike/tools/lipo $resources/tools/lipo

          cp ${windowsHelpers}/*.exe $resources

          cp ${highball-db}/recipes/{launchers,games,tweaks}/*.json $resources
          cp ${highball-db}/db/games/*.json $resources/db-games

          cp Resources/AppIcon.icns Resources/AppIcon.png $resources
          actool Resources/AppIcon.icon --compile icon \
            --platform macosx --minimum-deployment-target 14.0 \
            --app-icon AppIcon --output-partial-info-plist /dev/null
          cp icon/Assets.car $resources

          printf '%s' ${lib.escapeShellArg infoPlist} > $app/Contents/Info.plist

          # The Wine loader's restricted cross-architecture entitlement only
          # works with upstream's provisioning profile and signature, so take it
          # from the release. The signature doesn't cover AppleDouble `._*` files.
          unzip -q ${
            super.fetchurl {
              url = "https://github.com/gauthierpiarrette/highball/releases/download/v${finalAttrs.version}/Highball-${finalAttrs.version}.zip";
              hash = "sha256-y4HQnrJ0T73A/t52kmrj2zV19gp2s0h+tatnvBGhW34=";
            }
          } 'Highball.app/Contents/Helpers/WineLoader.app/*' -x '*/._*' -d upstream
          mkdir -p $app/Contents/Helpers
          cp -R upstream/Highball.app/Contents/Helpers/WineLoader.app $app/Contents/Helpers

          runHook postInstall
        '';

        # Leave upstream's signed Wine loader and the Windows helpers alone
        stripDebugList = [ "Applications/Highball.app/Contents/MacOS" ];
        # `lipo` is a `/bin/sh` script
        dontPatchShebangs = true;

        # After stripping, which would break the signatures
        postFixup = ''
          # The Swift runtime is in /usr/lib/swift
          install_name_tool -delete_rpath ${super.swiftPackages.stdlib}/lib/swift-6.2/macosx \
            $out/Applications/Highball.app/Contents/MacOS/Highball
          # rcodesign rewrites the Mach-Os copied read-only from the store
          chmod -R u+w $out/Applications/Highball.app
          rcodesign sign \
            --entitlements-xml-file Contents/MacOS/Highball:${entitlements} \
            --exclude Contents/Helpers/WineLoader.app \
            $out/Applications/Highball.app
        '';

        meta = {
          description = "Run Windows games on Apple Silicon";
          homepage = "https://gethighball.com";
          changelog = "https://github.com/gauthierpiarrette/highball/releases/tag/v${finalAttrs.version}";
          license = [
            lib.licenses.gpl3Only
            # The bundled highball-db
            lib.licenses.cc0
          ];
          platforms = [ "aarch64-darwin" ];
          sourceProvenance = [
            lib.sourceTypes.fromSource
            # Contents/Helpers/WineLoader.app, see `installPhase`
            lib.sourceTypes.binaryNativeCode
          ];
        };
      }
    );
}
