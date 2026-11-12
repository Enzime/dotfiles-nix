{
  nixosModule =
    { config, pkgs, ... }:
    let
      jre = pkgs.jdk17_headless;

      # Must match `minecraft.modLoaders` in the modpack's `manifest.json`
      forgeVersion = "1.20.1-47.4.0";

      # The Forge installer downloads Minecraft and its libraries itself so this has to be a FOD
      forgeInstall = pkgs.stdenvNoCC.mkDerivation {
        pname = "forge-server-install";
        version = forgeVersion;

        src = pkgs.fetchurl {
          url = "https://maven.minecraftforge.net/net/minecraftforge/forge/${forgeVersion}/forge-${forgeVersion}-installer.jar";
          hash = "sha256-8/V0ZeLL3DKBk/d7p/DJTLZEBfMe1VZ1PZJ16L3Abiw=";
        };

        dontUnpack = true;
        nativeBuildInputs = [ jre ];

        buildPhase = ''
          runHook preBuild
          export HOME="$TMPDIR"
          cp "$src" installer.jar
          java -jar installer.jar --installServer install
          runHook postBuild
        '';

        installPhase = ''
          runHook preInstall
          mkdir "$out"
          cp -r install/libraries "$out"
          runHook postInstall
        '';

        outputHashMode = "recursive";
        outputHash = "sha256-F0jgZ2oKauZu/5bVQsZs5P58dS6iA6oOon0ArbKxr1o=";
      };

      forgeServer =
        pkgs.runCommand "forge-server-${forgeVersion}"
          {
            nativeBuildInputs = [ pkgs.makeWrapper ];
            meta.mainProgram = "minecraft-server";
          }
          ''
            args="$out/share/forge/unix_args.txt"
            install -Dm644 ${forgeInstall}/libraries/net/minecraftforge/forge/${forgeVersion}/unix_args.txt "$args"
            substituteInPlace "$args" \
              --replace-fail "-DlibraryDirectory=libraries" "-DlibraryDirectory=${forgeInstall}/libraries" \
              --replace-fail "libraries/" "${forgeInstall}/libraries/"
            makeWrapper ${jre}/bin/java "$out/bin/minecraft-server" --append-flags "@$args nogui"
          '';

      # https://www.curseforge.com/minecraft/modpacks/auto-terrafirmacraft-evolved/files/9065994
      serverPack = pkgs.fetchzip {
        name = "atfc-server-pack-1.1.3";
        url = "https://mediafilez.forgecdn.net/files/9065/994/ATFC%201.20.1-1.1.3%20Server%20Pack.zip";
        hash = "sha256-MOgSgG8Kp/YM0Wqujba2rr+KBFMvzMq806SqYrlK/m0=";
        stripRoot = false;
      };
    in
    {
      services.minecraft-server.enable = true;
      services.minecraft-server.eula = true;
      services.minecraft-server.package = forgeServer;
      services.minecraft-server.jvmOpts = "-Xms2G -Xmx6G";
      # Only reachable over Tailscale since `tailscale0` is a trusted interface
      services.minecraft-server.openFirewall = false;

      services.minecraft-server.declarative = true;
      services.minecraft-server.serverProperties = {
        # Tailscale already restricts who can connect
        white-list = false;
        # Keep separate from the vanilla world which can't be loaded by 1.20.1
        level-name = "atfc";
        # Required for TFC terrain generation
        level-type = "tfc:overworld";
        # Avoid players getting kicked for flying while riding Create contraptions
        allow-flight = true;
      };

      # Overwrite files from the server pack on every start so upgrades apply cleanly
      systemd.services.minecraft-server.preStart = ''
        rm -rf mods kubejs
        ln -s ${serverPack}/mods mods
        cp -r --no-preserve=mode ${serverPack}/kubejs ${serverPack}/config ${serverPack}/defaultconfigs .
      '';

      preservation.preserveAt."/persist".directories = [
        {
          directory = config.services.minecraft-server.dataDir;
          user = "minecraft";
          group = "minecraft";
        }
      ];
    };
}
