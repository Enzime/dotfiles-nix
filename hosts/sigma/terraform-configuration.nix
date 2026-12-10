{ host, hostname, ... }:
{
  config,
  self',
  lib,
  ...
}:

let
  clan = self'.packages.clan-cli;
in
{
  resource.null_resource."install-${hostname}" = {
    provisioner.local-exec = {
      command =
        let
          targetHost = "root@sigma-installer";
        in
        ''
          set -ex

          # Remove this section when `clan machines install --update-hardware-config nixos-facter`
          # supports writing to `hosts/<host>/facter.json`
          ${lib.getExe clan} machines install ${hostname} \
            --update-hardware-config nixos-facter \
            --target-host ${targetHost} \
            -i '${config.resource.local_sensitive_file.ssh_deploy_key "filename"}' \
            --phases kexec \
            --yes --debug

          mv machines/${host}/facter.json hosts/${host}
          rm -d machines/${host}
          rm -d machines

          ${lib.getExe clan} machines install ${hostname} \
            --target-host ${targetHost} \
            --build-on remote \
            -i '${config.resource.local_sensitive_file.ssh_deploy_key "filename"}' \
            --phases disko,install,reboot \
            --yes --debug
        '';
    };
  };
}
