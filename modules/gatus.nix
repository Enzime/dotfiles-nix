{
  imports = [ "alerting" ];

  nixosModule =
    {
      options,
      config,
      pkgs,
      lib,
      ...
    }:
    let
      port = 8080;

      # Let's Encrypt certificates for these names aren't reported. The tailnet domain is kept out of
      # the repo in the `ct-tailnet-domain` var, every certificate for it is reported.
      expectedNames =
        let
          # Hosts Fastmail serves on domains that use it for mail
          fastmail =
            domain:
            map (host: "${host}.${domain}") [
              "mta-sts"
              "autoconfig"
              "autodiscover"
            ];
        in
        {
          "enzim.ee" = [
            "enzim.ee"
            "agents.enzim.ee"
            "monitoring.enzim.ee"
            "nextcloud.enzim.ee"
            "reflector.enzim.ee"
            "status.enzim.ee"
          ]
          ++ fastmail "enzim.ee"
          ++ fastmail "m.enzim.ee";
          "enzime.enterprises" = [
            "enzime.enterprises"
            "www.enzime.enterprises"
            # Fastmail's web hosting, until enzime.enterprises moves off Fastmail's nameservers
            "mail.enzime.enterprises"
          ]
          ++ fastmail "enzime.enterprises";
        };

      ct-monitor = pkgs.writeShellApplication {
        name = "ct-monitor";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.curl
          pkgs.jq
        ];
        text = ''
          expected=$(jq --null-input --compact-output --arg tailnet "$TAILNET_DOMAIN" \
            --argjson e ${lib.escapeShellArg (builtins.toJSON expectedNames)} '$e + {($tailnet): []}')

          api() {
            curl --fail --silent --show-error --max-time 60 \
              "https://api.certspotter.com/v1/issuances?domain=$1&include_subdomains=true&expand=dns_names&expand=issuer''${2:+&after=$2}"
          }

          push() {
            curl --fail --silent --show-error --max-time 30 --request POST \
              --header "Authorization: Bearer $GATUS_PUSH_TOKEN" \
              "http://127.0.0.1:${toString port}/api/v1/endpoints/$1/external?success=$2&error=$(jq --null-input --raw-output --arg e "$3" '$e | @uri')"
          }

          for domain in $(jq --null-input --raw-output --argjson e "$expected" '$e | keys[]'); do
            if [[ $domain == "$TAILNET_DOMAIN" ]]; then
              key="ct_tailnet"
            else
              key="ct_''${domain//./-}"
            fi
            cursor_file="$STATE_DIRECTORY/$domain"

            if [[ ! -e $cursor_file ]]; then
              # First run: skip past everything issued so far without reporting it
              after=""
              for _ in 1 2 3; do
                page=$(api "$domain" "$after") || continue 2
                last=$(jq --raw-output 'last.id // empty' <<<"$page")
                [[ -n $last ]] || break
                after=$last
              done
              echo "$after" > "$cursor_file"
              push "$key" true ""
              continue
            fi

            after=$(<"$cursor_file")
            page=$(api "$domain" "$after") || continue

            unexpected=$(jq --raw-output --arg domain "$domain" --argjson e "$expected" '
              [ .[]
                | select(
                    (.dns_names - $e[$domain] | length > 0)
                    or ((.issuer.friendly_name // .issuer.name // "") | test("Let.s Encrypt") | not)
                  )
                | "\(.dns_names | join(", ")) (\(.issuer.friendly_name // .issuer.name // "unknown issuer"))"
              ] | join("; ")
            ' <<<"$page")

            last=$(jq --raw-output 'last.id // empty' <<<"$page")
            [[ -z $last ]] || echo "$last" > "$cursor_file"

            if [[ -n $unexpected ]]; then
              push "$key" false "Unexpected certificates: $unexpected"
            else
              push "$key" true ""
            fi
          done
        '';
      };

      emailAlert = [ { type = "email"; } ];

      https =
        {
          name,
          url,
          conditions ? [ ],
          ignoreRedirect ? false,
        }:
        {
          inherit name url;
          group = "https";
          interval = "10m";
          client.ignore-redirect = ignoreRedirect;
          conditions = conditions ++ [ "[CERTIFICATE_EXPIRATION] > 336h" ];
          alerts = emailAlert;
        };
    in
    {
      imports = [
        {
          config = lib.optionalAttrs (options ? clan) {
            clan.core.vars.generators.ct-tailnet-domain = {
              prompts.domain = {
                description = "Tailnet DNS name, e.g. tail1234.ts.net";
                type = "line";
              };
              files.env = { };
              script = ''
                printf 'TAILNET_DOMAIN=%s\n' "$(cat "$prompts/domain")" > "$out/env"
              '';
            };
          };
        }
      ];

      services.gatus = {
        enable = true;
        settings = {
          web.port = port;
          # Public at https://status.enzim.ee through gaia
          ui = {
            title = "Status | enzim.ee";
            header = "enzim.ee";
            dashboard-heading = "Status";
            dashboard-subheading = "Checked every 10 minutes from my home server";
          };
          storage = {
            type = "sqlite";
            path = "/var/lib/gatus/data.db";
          };

          alerting.email = {
            from = "\${ALERT_FROM}";
            username = "\${SMTP_USERNAME}";
            password = "\${SMTP_PASSWORD}";
            host = "smtp.fastmail.com";
            port = 587;
            to = "\${ALERT_TO}";
            default-alert = {
              send-on-resolved = true;
              failure-threshold = 1;
              success-threshold = 1;
            };
          };

          endpoints = [
            (https {
              name = "enzim.ee";
              url = "https://enzim.ee/";
              ignoreRedirect = true;
              conditions = [ "[STATUS] == 302" ];
            })
            (https {
              name = "agents.enzim.ee";
              url = "https://agents.enzim.ee/_matrix/client/versions";
              conditions = [ "[STATUS] == 200" ];
            })
            (https {
              name = "reflector.enzim.ee";
              url = "https://reflector.enzim.ee/";
              ignoreRedirect = true;
              conditions = [ "[STATUS] < 500" ];
            })
            (https {
              name = "status.enzim.ee";
              url = "https://status.enzim.ee/";
              conditions = [ "[STATUS] == 200" ];
            })
            {
              name = "monitoring.enzim.ee";
              group = "tailnet";
              url = "https://monitoring.enzim.ee/mimir/";
              interval = "10m";
              # Clients authenticate with basic auth, so an anonymous request is refused
              conditions = [
                "[STATUS] == 401"
                "[CERTIFICATE_EXPIRATION] > 336h"
              ];
              alerts = emailAlert;
            }
            (https {
              name = "mta-sts.enzime.enterprises";
              url = "https://mta-sts.enzime.enterprises/.well-known/mta-sts.txt";
              conditions = [ "[STATUS] == 200" ];
            })
          ];

          external-endpoints = [
            {
              # Pushed by Grafana's Watchdog alert on gaia
              name = "gaia-watchdog";
              group = "monitoring";
              token = "\${GATUS_PUSH_TOKEN}";
              heartbeat.interval = "30m";
              alerts = emailAlert;
            }
          ]
          ++ map (domain: {
            name = domain;
            group = "ct";
            token = "\${GATUS_PUSH_TOKEN}";
            # ct-monitor runs every 30 minutes
            heartbeat.interval = "2h";
            alerts = emailAlert;
          }) (builtins.attrNames expectedNames ++ [ "tailnet" ]);
        };
      };

      systemd.services.gatus.serviceConfig.EnvironmentFile = [
        config.clan.core.vars.generators.alert-email.files.env.path
        config.clan.core.vars.generators.gatus-push-token.files.env.path
      ];

      # Polls SSLMate's Certificate Transparency search API
      systemd.services.ct-monitor = {
        description = "Report new certificates in Certificate Transparency logs to Gatus";
        after = [
          "gatus.service"
          "network-online.target"
        ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          Type = "oneshot";
          DynamicUser = true;
          StateDirectory = "ct-monitor";
          EnvironmentFile = [
            config.clan.core.vars.generators.gatus-push-token.files.env.path
            config.clan.core.vars.generators.ct-tailnet-domain.files.env.path
          ];
          ExecStart = lib.getExe ct-monitor;
        };
      };

      systemd.timers.ct-monitor = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "*:0/30";
          Persistent = true;
        };
      };
    };
}
