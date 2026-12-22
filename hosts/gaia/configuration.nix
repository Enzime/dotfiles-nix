{
  options,
  config,
  lib,
  ...
}:

{
  imports = [
    ./hardware-configuration.nix
    {
      config = lib.optionalAttrs (options ? clan) {
        clan.core.vars.generators.tailscale.prompts.auth-key.persist = true;
      };
    }
  ];

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  networking.hostId = "8425e349";

  services.openssh.openFirewall = lib.mkForce false;

  services.tailscale.authKeyFile = config.clan.core.vars.generators.tailscale.files.auth-key.path;
  services.tailscale.extraUpFlags = [ "--advertise-tags=tag:gaia" ];

  zramSwap.enable = true;
  zramSwap.memoryPercent = 250;

  services.restic.backups.b2.repository =
    "s3:https://s3.us-west-001.backblazeb2.com/enzime-restic-gaia";

  # Check that this can be bumped before changing it
  system.stateVersion = "25.11";
}
