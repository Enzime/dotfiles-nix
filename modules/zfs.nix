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

      # Failing sets off the "Unit failed" alert in `modules/monitoring.nix`
      systemd.services.zfs-health = {
        description = "Check the health of ZFS pools";
        startAt = "hourly";
        path = [ config.boot.zfs.package ];
        serviceConfig.Type = "oneshot";
        script = ''
          # Exits with 0 even when a pool is unhealthy
          case "$(zpool status -x 2>&1)" in
            # Installer images enable ZFS without having a pool
            "all pools are healthy" | "no pools available") ;;
            *)
              zpool status -v
              exit 1
              ;;
          esac
        '';
      };
    };
}
