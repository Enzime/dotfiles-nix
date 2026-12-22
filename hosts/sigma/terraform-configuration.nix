{ host, hostname, ... }:
{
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
      name = "restic-sigma";
    })
  ];

  resource.null_resource."install-${hostname}" = {
    depends_on = [ "b2_application_key.restic-sigma" ];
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
            --phases kexec \
            --yes --debug

          mv machines/${host}/facter.json hosts/${host}
          rm -d machines/${host}
          rm -d machines

          ${lib.getExe clan} machines install ${hostname} \
            --target-host ${targetHost} \
            --build-on remote \
            --phases disko,install,reboot \
            --yes --debug
        '';
    };
  };
}
