{
  imports = [ "perlless" ];

  nixosModule =
    {
      options,
      config,
      user,
      pkgs,
      lib,
      ...
    }:
    {
      imports = [
        {
          config = lib.optionalAttrs (options ? clan) {
            clan.core.vars.age.secretLocation = "/persist/clan-vars/age";

            # WORKAROUND: clan's age backend neither orders its decrypt units before
            # sysinit.target nor makes them wait for the key's mount, so mirror sops-nix's units
            # https://github.com/Mic92/sops-nix/blob/b18e01ce148eb3efff5de2f2d3181ca53b2b2a54/modules/sops/default.nix#L467-L501
            # https://github.com/Mic92/sops-nix/blob/b18e01ce148eb3efff5de2f2d3181ca53b2b2a54/modules/sops/secrets-for-users/default.nix#L33-L55
            systemd.services =
              let
                keyFile = "${config.clan.core.vars.age.secretLocation}/key.txt";
              in
              lib.mkIf (config.clan.core.vars.settings.secretStore == "age") {
                age-decrypt-secrets = {
                  before = [
                    "sysinit.target"
                    "sysinit-reactivation.target"
                  ];
                  unitConfig.RequiresMountsFor = [ keyFile ];
                };
                age-decrypt-user-secrets.unitConfig.WantsMountsFor = [ keyFile ];
              };
          };
        }
      ];

      preservation.enable = true;

      # The rolled back root would otherwise renumber system users on every boot
      services.userborn.passwordFilesLocation = "/var/lib/nixos";

      preservation.preserveAt."/persist" = {
        directories = [
          # Mounted before userborn runs
          {
            directory = "/var/lib/nixos";
            inInitrd = true;
          }
          "/var/lib/systemd"
          "/var/lib/alsa"
          "/var/lib/tailscale"
        ]
        ++ lib.optionals config.services.postgresql.enable [
          "/var/lib/postgresql"
        ];

        files = [
          {
            file = "/etc/machine-id";
            inInitrd = true;
          }
          {
            file = "/etc/zfs/zpool.cache";
            inInitrd = true;
          }
        ];

        users.${user} = config.home-manager.users.${user}.preservation;
      };

      boot.initrd.systemd.services.rollback = {
        description = "Rollback ZFS datasets to a pristine state";
        wantedBy = [ "initrd.target" ];
        requires = [ "zfs-import-rpool.service" ];
        after = [ "zfs-import-rpool.service" ];
        before = [ "sysroot.mount" ];
        path = builtins.attrValues { inherit (pkgs) zfs; };
        unitConfig.DefaultDependencies = "no";
        serviceConfig.Type = "oneshot";
        script = ''
          zfs rollback -r rpool/root@blank && echo "rollback complete"
        '';
      };

      # https://github.com/nix-community/preservation/blob/286737ba485f30c1687c833e66f5901a6c8dc019/docs/src/examples.md?plain=1#L32-L36
      systemd.suppressedSystemUnits = [ "systemd-machine-id-commit.service" ];

      # WORKAROUND: necessary while VMs don't have `vars` yet
      virtualisation.allVmVariants = {
        services.openssh.hostKeys = lib.mkForce [
          {
            path = "/persist/etc/ssh/ssh_host_ed25519_key";
            type = "ed25519";
          }
        ];
      };

      services.syncthing.dataDir = "/persist${config.users.users.${user}.home}/Sync";

      image.modules.iso-installer = {
        preservation.enable = lib.mkForce false;
      };
    };

  homeModule = {
    preservation = {
      directories = [
        "dotfiles"
        "Sync"
      ];
      files = [
        ".ssh/known_hosts"
        ".zsh_history"
      ];
    };

    # By default, zsh will use rename to atomically update `.zsh_history`
    # however this breaks our symlink-based persistence
    programs.zsh.initContent = ''
      setopt NO_HIST_SAVE_BY_COPY
    '';
  };
}
