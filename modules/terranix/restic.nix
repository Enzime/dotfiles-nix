# A bucket and key per machine, so that a break-in on one can't reach the others' backups
{ hostname, name }:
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
  resource.b2_bucket.${name} = {
    bucket_name = "enzime-${name}";
    bucket_type = "allPrivate";
  };

  resource.b2_application_key.${name} = {
    key_name = name;
    # Without `deleteFiles`, a break-in can't destroy backups. `restic prune` still works as it deletes
    # by name, which only hides files: https://www.backblaze.com/docs/cloud-storage-s3-compatible-app-keys
    capabilities = [
      "listBuckets"
      "listFiles"
      "readBuckets"
      "readFiles"
      "writeFiles"
    ];
    bucket_ids = [ (config.resource.b2_bucket.${name} "id") ];
    # So that a failure doesn't leave the machine without a key
    lifecycle.create_before_destroy = true;

    provisioner.local-exec = {
      command = ''
        set -ex

        echo '${lib.tf.ref "self.application_key_id"}' | ${lib.getExe clan} vars set --debug ${hostname} restic-backblaze/key-id

        echo '${lib.tf.ref "self.application_key"}' | ${lib.getExe clan} vars set --debug ${hostname} restic-backblaze/app-key

        ${lib.getExe clan} vars generate --debug ${hostname} --generator restic-backblaze-environment
      '';
    };
  };
}
