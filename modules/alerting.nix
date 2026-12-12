{
  nixosModule =
    {
      options,
      pkgs,
      lib,
      ...
    }:
    {
      imports = [
        {
          config = lib.optionalAttrs (options ? clan) {
            # SMTP credentials and addresses for alert emails, kept out of the repo
            clan.core.vars.generators.alert-email = {
              share = true;
              prompts.smtp-username = {
                description = "Fastmail login used to authenticate to SMTP";
                type = "line";
              };
              prompts.smtp-password = {
                description = "Fastmail app password with SMTP access";
                type = "hidden";
              };
              prompts.from = {
                description = "Address alerts are sent from";
                type = "line";
              };
              prompts.to = {
                description = "Address alerts are sent to";
                type = "line";
              };
              files.env = { };
              script = ''
                {
                  printf 'SMTP_USERNAME=%s\n' "$(cat "$prompts/smtp-username")"
                  printf 'SMTP_PASSWORD=%s\n' "$(cat "$prompts/smtp-password")"
                  printf 'ALERT_FROM=%s\n' "$(cat "$prompts/from")"
                  printf 'ALERT_TO=%s\n' "$(cat "$prompts/to")"
                } > "$out/env"
              '';
            };

            # Bearer token for pushing results to Gatus' external endpoints
            clan.core.vars.generators.gatus-push-token = {
              share = true;
              files.env = { };
              runtimeInputs = [ pkgs.openssl ];
              script = ''
                printf 'GATUS_PUSH_TOKEN=%s\n' "$(openssl rand -hex 32)" > "$out/env"
              '';
            };
          };
        }
      ];
    };
}
