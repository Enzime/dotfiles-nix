{
  nixosModule =
    { config, lib, ... }:
    lib.mkIf config.boot.zfs.enabled {
      # REMOVEME when all ZFS hosts have a `stateVersion` of at least 26.11
      boot.zfs.forceImportRoot = false;

      services.zfs.autoScrub.enable = true;
      services.zfs.autoScrub.interval = "weekly";

      systemd.services.zfs-mount.serviceConfig.ExecStart = [
        "${config.boot.zfs.package}/sbin/zfs mount -a -o remount"
      ];
    };
}
