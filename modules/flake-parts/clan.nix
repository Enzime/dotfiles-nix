{
  self,
  inputs,
  keys,
  ...
}:
{
  perSystem =
    { inputs', pkgs, ... }:
    {
      packages.clan-cli = inputs'.clan-core.packages.clan-cli.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [
          (pkgs.fetchpatch {
            name = "keep-flake-revision-in-machines-update.patch";
            url = "https://git.clan.lol/clan/clan-core/commit/32c758372049cc666bcf2ba0b477679bc0f05763.patch";
            # clan-cli's `src` is clan-core's `pkgs/clan-cli` without the tests
            relative = "pkgs/clan-cli";
            excludes = [ "*_test.py" ];
            hash = "sha256-HjI086paqMc64LYOqOB5AwqyrVsu92GULDeR4doniEE=";
          })
          (pkgs.fetchpatch {
            name = "keep-user-terminal-for-age-plugins.patch";
            url = "https://git.clan.lol/clan/clan-core/commit/4c357bc94af269f4729cf26e3e3bb7c084bf1dd9.patch";
            relative = "pkgs/clan-cli";
            excludes = [ "*_test.py" ];
            hash = "sha256-+OOBeg6DRsJBrb+tbgIx0MYF5ltZ+WmRSw83RAWNZSg=";
          })
          (pkgs.fetchpatch {
            name = "only-decrypt-machine-keys-a-secret-is-encrypted-to.patch";
            url = "https://git.clan.lol/clan/clan-core/commit/0e9b36270124ba24ab0026d5a59091cec6f13756.patch";
            relative = "pkgs/clan-cli";
            # `excludes` doesn't drop new files like the test this adds
            includes = [ "clan_lib/vars/secret_modules/age.py" ];
            hash = "sha256-OgRPWGJb2wXpuEi0TtOYG8gBUnSVKcHaNgXy4ZXmPK0=";
          })
          (pkgs.fetchpatch {
            name = "decrypt-each-machine-key-at-most-once.patch";
            url = "https://git.clan.lol/clan/clan-core/commit/4f71693a00cfa81743d23e0e50a00dd6cc9b935b.patch";
            relative = "pkgs/clan-cli";
            includes = [ "clan_lib/vars/secret_modules/age.py" ];
            hash = "sha256-+tvsBZmWMzM0C8p1RUKAyWLecyMUGV/KgD8V15gmIi4=";
          })
        ];
      });
    };

  clan = {
    meta.name = "Enzime";

    pkgsForSystem = system: inputs.nixpkgs.legacyPackages.${system};

    secrets.age.plugins = [ "age-plugin-1p" ];
    vars.settings.secretStore = "age";
    vars.settings.age.externalStore = true;
    vars.settings.recipients.default = [ keys.users.enzime ];

    machines = builtins.mapAttrs (hostname: configuration: {
      imports = configuration._module.args.modules;

      config = {
        _module.args = configuration._module.specialArgs;
      };
    }) (self.baseNixosConfigurations // self.baseDarwinConfigurations);

    inventory.machines = builtins.mapAttrs (hostname: _: {
      machineClass = "darwin";
    }) self.baseDarwinConfigurations;

    inventory.instances = {
      emergency-access = {
        module = {
          name = "emergency-access";
          input = "clan-core";
        };
        roles.default.tags.nixos = { };
      };

      sshd = {
        module = {
          name = "sshd";
          input = "clan-core";
        };
        roles.server.tags.all = { };
        roles.client.tags.all = { };
      };

      root-password = {
        module = {
          name = "users";
          input = "clan-core";
        };
        roles.default.tags.nixos = { };
        roles.default.settings.user = "root";
        roles.default.settings.prompt = false;
      };

      primary-user-password = {
        module = {
          name = "users";
          input = "clan-core";
        };
        roles.default.tags.nixos = { };
        roles.default.settings.prompt = false;
      };

      wifi = {
        module = {
          name = "wifi";
          input = "clan-core";
        };
        roles.default.settings.networks.home = { };
        roles.default.settings.networks.hotspot = { };
        roles.default.settings.networks.jaden = { };
        roles.default.tags.wireless-personal = { };
      };

      test-synapse = {
        module = {
          name = "matrix-synapse";
          input = "clan-core";
        };
        roles.default = {
          machines.gaia.settings = {
            acmeEmail = "letsencrypt@enzim.ee";
            server_tld = "test.enzim.ee";
            app_domain = "matrix.test.enzim.ee";
            users.admin.admin = true;
            users.enzime = { };
          };
          extraModules = [ ../../modules/nixos/matrix-server.nix ];
        };
      };
    };

    specialArgs = { inherit inputs; };
  };
}
