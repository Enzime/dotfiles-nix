{ user, ... }:

{
  imports = [ ./hardware-configuration.nix ];

  services.fwupd.enable = true;
  services.fwupd.extraRemotes = [ "lvfs-testing" ];
  services.fwupd.uefiCapsuleSettings.DisableCapsuleUpdateOnDisk = true;

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  networking.hostId = "215212b4";

  nix.registry.ln.to = {
    type = "git";
    url = "file:///home/${user}/Code/nixpkgs";
  };

  services.tailscale.useRoutingFeatures = "client";

  services.fprintd.enable = true;

  preservation.preserveAt."/persist".directories = [ "/var/lib/fprint" ];

  services.restic.backups.b2.repository =
    "s3:https://s3.us-west-001.backblazeb2.com/enzime-restic-sigma";

  programs.captive-browser.interface = "wlp170s0";

  # Check that this can be bumped before changing it
  system.stateVersion = "24.11";
}
