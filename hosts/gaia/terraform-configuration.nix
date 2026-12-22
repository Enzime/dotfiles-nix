{
  host,
  hostname,
  keys,
  ...
}:
{
  config,
  inputs',
  lib,
  ...
}:

let
  clan = inputs'.clan-core.packages.clan-cli;
in
{
  imports = [
    (import ../../modules/terranix/restic.nix {
      inherit hostname;
      name = "restic-gaia";
    })
  ];

  terraform.required_providers.vultr.source = "vultr/vultr";

  data.onepassword_item.vultr = {
    vault = "r3fgka56ukyvdslqp3jxc37e3q";
    uuid = "opx77xjtmxbnrht6k46q5fegsy";
  };

  provider.vultr.api_key = config.data.onepassword_item.vultr "credential";

  resource.vultr_ssh_key.enzime = {
    name = "Enzime";
    ssh_key = keys.users.enzime;
  };

  data.vultr_os.debian = {
    filter = {
      name = "name";
      values = [ "Debian 13 x64 (trixie)" ];
    };
  };

  resource.vultr_instance.${hostname} = {
    label = hostname;
    region = "sgp";
    plan = "vc2-2c-4gb";
    os_id = config.data.vultr_os.debian "id";
    enable_ipv6 = true;
    ssh_key_ids = [ (config.resource.vultr_ssh_key.enzime "id") ];
    backups = "disabled";
    lifecycle.ignore_changes = [ "ssh_key_ids" ];
  };

  resource.tailscale_oauth_client."hoopsnake-${hostname}" = {
    description = "Hoopsnake on ${hostname}";
    scopes = [
      "auth_keys"
      "devices:core"
    ];
    tags = [ "tag:initrd" ];

    provisioner.local-exec = {
      command = ''
        set -ex

        echo '${lib.tf.ref "self.id"}' | ${lib.getExe clan} vars set --debug ${hostname} hoopsnake/tailscale-client-id

        echo '${lib.tf.ref "self.key"}' | ${lib.getExe clan} vars set --debug ${hostname} hoopsnake/tailscale-client-secret
      '';
    };
  };

  # Tagged because keys created through an OAuth client are tailnet-owned. Only gaia uses an auth
  # key; user-owned machines like sigma log in interactively instead.
  resource.tailscale_tailnet_key.${hostname} = {
    description = hostname;
    expiry = 7776000; # 90 days
    reusable = true;
    preauthorized = true;
    recreate_if_invalid = "always";
    tags = [ "tag:${hostname}" ];

    provisioner.local-exec = {
      command = "echo '${lib.tf.ref "self.key"}' | ${lib.getExe clan} vars set --debug ${hostname} tailscale/auth-key";
    };
  };

  # WORKAROUND: Append `true` to `.bashrc` as `ssh-copy-id` can't handle
  # when `ssh user@host exit` returns a non-zero exit code which occurs
  # when `bash` is your login shell and the last command in `.bashrc`
  # returns a non-zero exit code.
  resource.null_resource."install-${hostname}" = {
    triggers = {
      instance_id = config.resource.vultr_instance.${hostname} "id";
    };
    depends_on = [
      "b2_application_key.restic-gaia"
      "tailscale_tailnet_key.${hostname}"
      "tailscale_oauth_client.hoopsnake-${hostname}"
    ];
    provisioner.local-exec = {
      command =
        let
          targetHost = "root@${config.resource.vultr_instance.${hostname} "main_ip"}";
        in
        ''
          set -ex

          until ssh -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new ${targetHost} exit 0; do
            sleep 5
          done

          if ! ssh ${targetHost} exit; then
            ssh ${targetHost} "echo true >> ~/.bashrc"
          fi

          # assert that it worked!
          ssh ${targetHost} exit

          # Remove this section when `clan machines install --update-hardware-config nixos-facter`
          # supports writing to `hosts/<host>/facter.json`
          ${lib.getExe clan} machines install ${hostname} \
            --update-hardware-config nixos-facter \
            --target-host ${targetHost} \
            --phases kexec \
            --yes --debug

          mv machines/${host}/facter.json hosts/${host}
          rm -d machines/${host}
          rm -d machines
          git add --intent-to-add machines/gaia/facter.json

          ${lib.getExe clan} machines install ${hostname} \
            --target-host ${targetHost} \
            --build-on remote \
            --phases disko,install,reboot \
            --yes --debug
        '';
    };
  };
}
