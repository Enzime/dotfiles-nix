{
  imports = [
    "acme"
    "alerting"
  ];

  nixosModule =
    {
      config,
      inputs,
      pkgs,
      lib,
      ...
    }:
    let
      # One mountpoint per device: bind mounts repeat their device's usage and read-only filesystems
      # are always full
      filesystemUsage =
        selector:
        let
          usage =
            mountpoint:
            let
              s = "${selector}${lib.optionalString (mountpoint != null) '', mountpoint=~"${mountpoint}"''}";
            in
            "topk by (instance, device) (1, 1 - node_filesystem_avail_bytes{${s}} / node_filesystem_size_bytes{${s}} and on(instance, device, mountpoint) node_filesystem_readonly == 0)";
        in
        "(${
          lib.concatMapStringsSep " or on(instance, device) " usage [
            "/[^/]*"
            "/[^/]+/[^/]+"
            null
          ]
        })";

      # WORKAROUND: clan's Disk Usage panel shows read-only filesystems and every bind mount
      clanDashboards = pkgs.applyPatches {
        name = "clan-monitoring-dashboards";
        src = "${inputs.clan-core}/clanServices/monitoring/dashboards";
        patches = [
          (pkgs.fetchpatch {
            name = "hide-read-only-filesystems-and-bind-mounts-in-disk-usage.patch";
            url = "https://git.clan.lol/Enzime/clan-core/commit/fd8e5128b5055dfb9d2179b2afa5903448b5c61f.patch";
            relative = "clanServices/monitoring/dashboards";
            hash = "sha256-yMO4aei0MCJHDuThkrSkIAsaF+xqG7RO5O5QMlG5OCY=";
          })
        ];
      };

      hostname = "monitoring.enzim.ee";

      mimir = config.services.mimir.configuration.server;
      loki = config.services.loki.configuration.server;
      grafana = config.services.grafana.settings.server;

      tailnetOnly = ''
        allow 100.64.0.0/10;
        allow fd7a:115c:a1e0::/48;
        deny all;
      '';

      # Gatus on phi-nixos, see `modules/gatus.nix`
      gatus = "http://100.102.87.29:8080";
      gatusWatchdogUrl = "${gatus}/api/v1/endpoints/monitoring_gaia-watchdog/external?success=true";

      statusPageOffline = pkgs.writeTextDir "offline.html" ''
        <!doctype html>
        <html lang="en">
          <head>
            <meta charset="utf-8">
            <title>Status unavailable</title>
          </head>
          <body>
            <h1>Status unavailable</h1>
            <p>The machine that runs the checks is offline. Please try again later.</p>
          </body>
        </html>
      '';

      rule =
        {
          uid,
          title,
          expr,
          for ? "5m",
          summary,
          labels ? { },
        }:
        {
          inherit uid title labels;
          condition = "B";
          data = [
            {
              refId = "A";
              relativeTimeRange = {
                from = 600;
                to = 0;
              };
              datasourceUid = "mimir";
              model = {
                refId = "A";
                inherit expr;
                instant = true;
              };
            }
            {
              refId = "B";
              datasourceUid = "__expr__";
              model = {
                refId = "B";
                type = "threshold";
                expression = "A";
                conditions = [
                  {
                    evaluator = {
                      type = "gt";
                      params = [ 0 ];
                    };
                  }
                ];
              };
            }
          ];
          "for" = for;
          noDataState = "OK";
          execErrState = "Error";
          annotations.summary = summary;
        };
    in
    {
      # Resolves to gaia's tailnet addresses. Clients push to Mimir and Loki here, see the routes in
      # clan-core's monitoring README.
      services.nginx.virtualHosts.${hostname} = {
        forceSSL = true;
        # WORKAROUND: issued while the name pointed at gaia's public addresses, HTTP-01 can't renew it
        enableACME = true;
        locations = {
          "/" = {
            proxyPass = "http://127.0.0.1:${toString grafana.http_port}/";
            proxyWebsockets = true;
            extraConfig = tailnetOnly;
          };
          "/mimir/" = {
            basicAuthFile = "/run/nginx/credentials/mimir-auth-htpasswd";
            proxyPass = "http://127.0.0.1:${toString mimir.http_listen_port}${mimir.http_path_prefix}/";
            extraConfig = tailnetOnly;
          };
          "/loki/" = {
            basicAuthFile = "/run/nginx/credentials/loki-auth-htpasswd";
            proxyPass = "http://127.0.0.1:${toString loki.http_listen_port}${loki.http_path_prefix}/";
            extraConfig = tailnetOnly;
          };
          # Adds to the one from Nixpkgs. nginx drops the global headers in a location that sets its own,
          # and `recommendedProxySettings` does nothing here as Nixpkgs doesn't use `proxyPass`.
          "/auth".extraConfig = ''
            proxy_set_header X-Forwarded-For $remote_addr;
            proxy_set_header X-Forwarded-Host $host;
            proxy_set_header X-Forwarded-Proto $scheme;
            proxy_set_header X-Forwarded-Server $hostname;
            proxy_set_header X-Real-IP $remote_addr;
          '';
        };
      };

      # Log into Grafana as the Tailscale user, Mimir and Loki keep basic auth for the clients
      services.nginx.tailscaleAuth = {
        enable = true;
        virtualHosts = [ hostname ];
      };

      # Public, read-only view of Gatus on phi-nixos
      services.nginx.virtualHosts."status.enzim.ee" = {
        forceSSL = true;
        enableACME = true;
        extraConfig = ''
          error_page 502 504 /offline.html;
        '';
        locations."/" = {
          proxyPass = gatus;
          extraConfig = ''
            limit_except GET {
              deny all;
            }
            # Fail fast when phi-nixos is off
            proxy_connect_timeout 5s;
          '';
        };
        # Pushes only come over the tailnet
        locations."~ ^/api/v1/endpoints/[^/]+/external".return = "404";
        locations."= /offline.html" = {
          root = statusPageOffline;
          extraConfig = "internal;";
        };
      };

      # Grafana used to be served at http://gaia/grafana/
      services.nginx.virtualHosts.gaia.locations."/" = {
        return = "301 https://${hostname}/";
        extraConfig = tailnetOnly;
      };

      # Otherwise nginx answers names without a vhost or certificate with the first vhost's certificate
      services.nginx.virtualHosts."_" = {
        default = true;
        rejectSSL = true;
        locations."/".return = "444";
      };

      services.nginx.preStart = ''
        ln -sfn "$CREDENTIALS_DIRECTORY" /run/nginx/credentials
      '';
      systemd.services.nginx.serviceConfig.LoadCredential = [
        "mimir-auth-htpasswd:${config.clan.core.vars.generators.mimir-auth.files.htpasswd.path}"
        "loki-auth-htpasswd:${config.clan.core.vars.generators.loki-auth.files.htpasswd.path}"
      ];

      services.grafana.settings = {
        # Served at / rather than clan's /grafana/
        server.root_url = lib.mkForce "https://${hostname}/";
        "auth.proxy" = {
          enabled = true;
          header_name = "X-Webauth-User";
          header_property = "username";
          auto_sign_up = true;
          # Only nginx may set the headers
          whitelist = "127.0.0.1, ::1";
          headers = "Name:X-Webauth-Name";
        };
        # Only users let through by `services.nginx.tailscaleAuth` get here
        users.auto_assign_org_role = "Admin";
        smtp = {
          enabled = true;
          host = "smtp.fastmail.com:587";
          startTLS_policy = "MandatoryStartTLS";
          user = "$__env{SMTP_USERNAME}";
          password = "$__env{SMTP_PASSWORD}";
          from_address = "$__env{ALERT_FROM}";
          from_name = "Grafana";
        };
      };

      systemd.services.grafana.serviceConfig.EnvironmentFile = [
        config.clan.core.vars.generators.alert-email.files.env.path
        config.clan.core.vars.generators.gatus-push-token.files.env.path
      ];

      services.grafana.provision.dashboards.settings.providers = lib.mkForce [
        {
          name = "clan";
          options.path = clanDashboards;
        }
      ];

      # Defaults to the first private address, which is Tailscale's and comes up after Mimir
      services.mimir.configuration.querier.ring.instance_addr = "127.0.0.1";

      # For the patched Disk Usage panel
      services.mimir.configuration.limits.enabled_promql_experimental_functions = "sort_by_label";

      services.grafana.provision.alerting = {
        contactPoints.settings = {
          apiVersion = 1;
          contactPoints = [
            {
              orgId = 1;
              name = "email";
              receivers = [
                {
                  uid = "email";
                  type = "email";
                  settings.addresses = "\${ALERT_TO}";
                  disableResolveMessage = false;
                }
              ];
            }
            {
              orgId = 1;
              name = "gatus-watchdog";
              receivers = [
                {
                  uid = "gatus-watchdog";
                  type = "webhook";
                  settings = {
                    url = gatusWatchdogUrl;
                    httpMethod = "POST";
                    authorization_scheme = "Bearer";
                    authorization_credentials = "\${GATUS_PUSH_TOKEN}";
                  };
                  disableResolveMessage = true;
                }
              ];
            }
          ];
        };

        policies.settings = {
          apiVersion = 1;
          policies = [
            {
              orgId = 1;
              receiver = "email";
              group_by = [
                "alertname"
                "instance"
              ];
              routes = [
                {
                  receiver = "gatus-watchdog";
                  object_matchers = [
                    [
                      "watchdog"
                      "="
                      "true"
                    ]
                  ];
                  group_wait = "0s";
                  group_interval = "1m";
                  repeat_interval = "5m";
                }
              ];
            }
          ];
        };

        rules.settings = {
          apiVersion = 1;
          groups = [
            {
              orgId = 1;
              name = "hosts";
              folder = "alerts";
              interval = "1m";
              rules = map rule [
                {
                  uid = "watchdog";
                  title = "Watchdog";
                  # Always firing; Gatus alerts when these notifications stop arriving
                  expr = "vector(1)";
                  for = "0s";
                  labels.watchdog = "true";
                  summary = "Heartbeat from Grafana on gaia";
                }
                {
                  uid = "unit-failed";
                  title = "Unit failed";
                  # clan's `nixos_systemd_unit_state` only covers enabled NixOS services
                  expr = ''node_systemd_unit_state{state="failed"} > 0'';
                  summary = "{{ $labels.name }} failed on {{ $labels.instance }}";
                }
                {
                  uid = "disk-almost-full";
                  title = "Disk almost full";
                  expr = "${filesystemUsage ''fstype!~"tmpfs|ramfs"''} > 0.9";
                  for = "30m";
                  summary = "{{ $labels.mountpoint }} on {{ $labels.instance }} is over 90% full";
                }
              ];
            }
          ];
        };
      };

      preservation.preserveAt."/persist".directories = [
        # Mimir uses `DynamicUser`, so its state lives in /var/lib/private/mimir
        {
          directory = "/var/lib/private";
          mode = "0700";
        }
        {
          directory = config.services.loki.dataDir;
          inherit (config.services.loki) user group;
        }
        {
          directory = config.services.grafana.dataDir;
          user = "grafana";
          group = "grafana";
        }
      ];
    };
}
