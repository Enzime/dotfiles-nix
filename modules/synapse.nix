{
  imports = [ "acme" ];

  nixosModule =
    {
      options,
      config,
      pkgs,
      lib,
      ...
    }:
    let
      cfg = config.services.matrix-synapse;
      db = cfg.settings.database.args;
      listener = lib.head cfg.settings.listeners;

      # None of them are admins
      users = [
        "enzime"
        "hermes"
      ];
    in
    {
      imports = [
        {
          config = lib.optionalAttrs (options ? clan) {
            clan.core.vars.generators = lib.genAttrs' users (
              user:
              lib.nameValuePair "matrix-${user}" {
                files.password = { };
                runtimeInputs = [
                  pkgs.coreutils
                  pkgs.xkcdpass
                ];
                script = ''
                  xkcdpass --numwords 6 --delimiter - --count 1 | tr -d "\n" > "$out"/password
                '';
              }
            );
          };
        }
      ];

      services.matrix-synapse.enable = true;
      services.matrix-synapse.settings = {
        server_name = "agents.enzim.ee";
        # Where my other account is
        federation_domain_whitelist = [ "nixos.dev" ];
        # Other servers try port 8448 without this
        serve_server_wellknown = true;
        registration_shared_secret_path = "${cfg.dataDir}/registration_shared_secret";

        # WORKAROUND: Hermes drops messages when rate limited
        # https://github.com/NousResearch/hermes-agent/pull/56486
        rc_message.per_second = 20;
        rc_message.burst_count = 200;
      };

      # Only sets the password when it creates the account
      systemd.services.matrix-synapse.serviceConfig.ExecStartPost = map (
        user:
        "+${
          lib.concatStringsSep " " [
            (lib.getExe' cfg.package "register_new_matrix_user")
            "--config ${cfg.configFile}"
            "--exists-ok"
            "--no-admin"
            "--user ${user}"
            "--password-file ${config.clan.core.vars.generators."matrix-${user}".files.password.path}"
          ]
        }"
      ) users;

      services.postgresql.enable = true;
      services.postgresql.ensureUsers = [ { name = db.user; } ];

      # `ensureDatabases` can't set the C locale Synapse requires
      systemd.services.postgresql-setup.script = lib.mkAfter ''
        psql -l | grep -q ${db.database} ||
          createdb -O ${db.user} -E UTF8 -l C -T template0 ${db.database}
      '';

      services.nginx.virtualHosts.${cfg.settings.server_name} = {
        forceSSL = true;
        enableACME = true;
        locations = lib.genAttrs [ "/_matrix" "/.well-known/matrix" ] (_: {
          proxyPass = "http://${lib.head listener.bind_addresses}:${toString listener.port}";
          # Synapse limits logins by the first address in X-Forwarded-For, and the recommended
          # settings keep what the client put there
          recommendedProxySettings = false;
          extraConfig = ''
            proxy_set_header Host $host;
            proxy_set_header X-Forwarded-For $remote_addr;
            proxy_set_header X-Forwarded-Proto $scheme;
            proxy_set_header X-Forwarded-Host $host;
            proxy_set_header X-Forwarded-Server $hostname;
            proxy_set_header X-Real-IP $remote_addr;
          '';
        });
      };

      preservation.preserveAt."/persist".directories = [
        {
          directory = cfg.dataDir;
          user = "matrix-synapse";
          group = "matrix-synapse";
        }
      ];
    };
}
