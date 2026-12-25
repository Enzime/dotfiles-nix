let
  shared =
    {
      config,
      configRevision,
      inputs,
      user,
      hostname,
      keys,
      pkgs,
      lib,
      ...
    }:
    {
      # Add flake revision to `nixos-version --json`
      system.configurationRevision = configRevision.full;

      networking.hostName = hostname;

      time.timeZone = "Australia/Melbourne";

      nix.channel.enable = false;

      environment.systemPackages =
        (builtins.attrValues {
          inherit (pkgs)
            killall
            nix-output-monitor
            ranger
            sshfs
            unzip
            wget
            zip
            ;
        })
        ++ [
          inputs.home-manager.packages.${pkgs.stdenv.hostPlatform.system}.default
          inputs.clan-core.packages.${pkgs.stdenv.hostPlatform.system}.clan-cli
        ];

      users.users.root = {
        openssh.authorizedKeys.keys = builtins.attrValues { inherit (keys.users) enzime; };
      };

      users.users.${user} = {
        # WORKAROUND: Fixes alacritty's terminfo not being found on macOS over SSH
        shell = pkgs.zsh;
        openssh.authorizedKeys.keys = builtins.attrValues { inherit (keys.users) enzime; };
      };

      # Generate `/etc/nix/inputs/<input>` and `/etc/nix/registry.json` using FUP
      nix.linkInputs = true;
      nix.generateNixPathFromInputs = true;
      nix.generateRegistryFromInputs = true;

      nix.registry.d.to = {
        type = "git";
        url = "file://${config.users.users.${user}.home}/dotfiles";
      };
      nix.registry.n.to = {
        id = "nixpkgs";
        type = "indirect";
      };

      # By default NixOS and nix-darwin oversubscribe a lot (max-jobs = auto, cores = 0)
      # instead we would rather only oversubscribe a little bit
      nix.settings.cores = 2;

      # Override Clan's default using mkDefault (1000)
      nix.settings.min-free = lib.mkOverride 500 (3 * 1024 * 1024 * 1024);
      nix.settings.max-free = lib.mkOverride 500 (10 * 1024 * 1024 * 1024);

      nix.settings.builders-use-substitutes = true;

      nix.settings.secret-key-files = lib.mkIf (keys.signing ? ${hostname}) [ "/etc/nix/key" ];

      nix.settings.trusted-public-keys = builtins.attrValues (
        lib.optionalAttrs (keys.signing ? ${hostname}) {
          self = keys.signing.${hostname};
        }
      );

      home-manager.users.root.home.stateVersion = "26.05";

      # We don't use `programs.ssh.extraConfig` because the SSH module
      # sets a bunch of settings we don't necessarily want
      home-manager.users.root.home.file.".ssh/config".text =
        let
          hostKey = (lib.findFirst (k: k.type == "ed25519") { } config.services.openssh.hostKeys).path;
        in
        ''
          Host *
            IdentityFile ${hostKey}
        '';

      services.openssh.enable = true;

      services.tailscale.enable = true;

      programs.zsh.enable = true;

      programs.nix-index-database.comma.enable = true;
    };

  preservationStub =
    { lib, ... }:
    {
      key = "preservation#stub";

      options.preservation = lib.mkOption { type = lib.types.lazyAttrsOf lib.types.unspecified; };
    };
in
{
  imports = [
    "alacritty"
    "builder"
    "cache"
    "clan"
    "flakes"
    "ghostty"
    "sops"
    "syncthing"
    "variants"
    "vcs"
    "vm"
    "vscode"
    "xdg"
    "zfs"
  ];

  nixosModule =
    {
      config,
      user,
      hostname,
      pkgs,
      lib,
      ...
    }:
    {
      imports = [ shared ];

      i18n.defaultLocale = "en_AU.UTF-8";

      environment.etc."nixos".source = "${config.users.users.${user}.home}/dotfiles";

      hardware.enableRedistributableFirmware = true;

      boot.loader.systemd-boot.configurationLimit = lib.mkDefault 5;

      environment.systemPackages = builtins.attrValues { inherit (pkgs) systemctl-tui; };

      programs.neovim.enable = true;
      programs.neovim.vimAlias = true;
      programs.neovim.defaultEditor = true;

      networking.firewall.trustedInterfaces = [ config.services.tailscale.interfaceName ];

      # Alloy pushes over the tailnet and spends its whole stop timeout retrying if tailscaled
      # stops first
      systemd.services.alloy = lib.mkIf config.services.alloy.enable {
        after = [ "tailscaled.service" ];
      };

      services.openssh.settings.PermitRootLogin = "prohibit-password";

      users.users.${user} = {
        isNormalUser = true;
        extraGroups = [ "wheel" ];
      };

      image.modules.iso-installer = {
        networking.hostName = lib.mkForce "${hostname}-installer";

        # Use `<user>` instead of `nixos`
        users.users.nixos.enable = false;

        services.getty.autologinUser = lib.mkForce user;

        users.users.${user} = {
          hashedPasswordFile = lib.mkForce null;
          # `su`, `swaylock` and `polkit` are all broken with an empty password
          password = "apple";
          extraGroups = [ "networkmanager" ];
        };

        users.users.root.hashedPasswordFile = lib.mkForce null;
      };
    };

  darwinModule =
    {
      user,
      host,
      inputs,
      options,
      config,
      pkgs,
      lib,
      ...
    }:
    {
      imports = [ shared ];

      system.primaryUser = user;

      # Used for `system.nixpkgsRevision`
      nixpkgs.source = inputs.nixpkgs;

      # This already gets set by FUP
      nixpkgs.flake.setFlakeRegistry = false;
      nixpkgs.flake.setNixPath = false;

      networking.computerName = host;

      environment.etc."nix-darwin".source = "${config.users.users.${user}.home}/dotfiles";

      # WORKAROUND: Avoid P-256 (`ecdh-sha2-nistp256`) for key exchange when hybrid ML-KEM is
      # available. Apple's `crypto.conf` prefers it and `programs.ssh.extraConfig` is read too late
      # to override that
      # https://github.com/nix-darwin/nix-darwin/pull/1938
      environment.etc."ssh/ssh_config.d/050-pq-kex.conf".text =
        assert !(options.programs.ssh ? prependConfig);
        ''
          KexAlgorithms ^mlkem768x25519-sha256,sntrup761x25519-sha512
        '';

      environment.shells = [ pkgs.zsh ];

      # Make Apple's `/usr/bin` developer tool shims error out instead of
      # prompting to install the Command Line Tools
      environment.appleDeveloperTools.block = true;

      users.users.root = {
        uid = 0;
        # Necessary otherwise `home-manager` will error out
        home = "/var/root";
        # WORKAROUND: Fixes alacritty's terminfo not being found over SSH
        shell = pkgs.zsh;
      };

      users.users.${user} = {
        uid = 501;
        home = "/Users/${user}";
      };

      users.knownUsers = [
        "root"
        user
      ];

      nix.gc.automatic = true;
      nix.gc.interval.Hour = 9;
      nix.gc.interval.Minute = 15;
      nix.gc.options = "--delete-older-than 14d";

      nix.settings.min-free = 20 * 1024 * 1024 * 1024;
      nix.settings.max-free = 50 * 1024 * 1024 * 1024;

      nix.settings.sandbox = "relaxed";

      services.tailscale.overrideLocalDns = lib.mkDefault true;
    };

  homeModule =
    {
      config,
      inputs,
      pkgs,
      lib,
      ...
    }:
    let
      inherit (pkgs.stdenv) hostPlatform;
    in
    {
      imports = [ preservationStub ];

      home.stateVersion = "26.05";

      # Replace `with pkgs;` with `inherit (pkgs)`
      # https://nix.dev/anti-patterns/language#with-attrset-expression
      home.packages = builtins.attrValues {
        inherit (pkgs)
          peco
          ripgrep
          jq
          htop
          ranger
          tmux
          tree
          magic-wormhole-rs
          hishtory
          zellij
          ;

        reptyr = lib.mkIf hostPlatform.isLinux pkgs.reptyr;
      };

      # Allow fonts to be specified in `home.packages`
      fonts.fontconfig.enable = true;

      xdg.configFile."home-manager".source =
        config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles";

      # Remove this once we have autoGenFromInputs for home-manager
      home.extraBuilderCommands =
        assert (!(config.nix or { }) ? linkInputs);
        "ln -sv ${inputs.self} $out/dotfiles";

      home.sessionVariables = {
        EDITOR = "vim";
        VISUAL = "vim";
        MANROFFOPT = "-P -c";
        GOPATH = "${config.xdg.dataHome}/go";
      };

      home.file.".ssh/config".text = lib.mkAfter ''
        Host phi
          HostName phi-nixos

        Include config.local
      '';

      home.file.".wgetrc".text = ''
        content_disposition=on
        continue=on
        no_parent=on
        robots=off
      '';

      programs.aria2.enable = true;
      programs.aria2.settings = {
        continue = true;
      };

      programs.zsh = {
        enable = true;
        # If this option is not disabled
        # `home-manager` installs `nix-zsh-completions`
        # which conflicts with `nix` in `home.packages`
        enableCompletion = false;

        prezto = {
          enable = true;

          pmoduleDirs = [ "${pkgs.zsh-you-should-use}/share/zsh/plugins" ];

          pmodules = [
            "environment"
            "terminal"
            "you-should-use"
            "editor"
            "history"
            "directory"
            "spectrum"
            # `git` just needs to be before `completion`
            "git"
            "completion"
            "prompt"
          ];
        };

        history = {
          extended = true;
          save = 1000000;
          size = 1000000;

          ignoreSpace = true;

          ignoreDups = true;
          expireDuplicatesFirst = true;
        };

        initContent = lib.readFile ../files/zshrc + ''
          if [[ -d ~/.hishtory ]]; then
            source ${pkgs.hishtory}/share/hishtory/config.zsh
          fi
        '';

        shellAliases = {
          _ = "\\sudo ";
          sudo = ''printf "zsh: command not found: sudo\n"'';

          ls = "ls -F --color=auto";

          arg = "alias | rg --";
          l = "ls -lah";
          nb = "nix build";
          nbl = "nb -L";
          sr = "_ ranger";
          w = "where -s";
        };
      };

      programs.nix-index-database.comma.enable = true;

      programs.direnv.enable = true;
      programs.direnv.nix-direnv.enable = true;

      programs.neovim.enable = true;
      programs.neovim.vimAlias = true;
      programs.neovim.plugins = [
        # Plugins that are always loaded
        pkgs.vimPlugins.vim-surround
        pkgs.vimPlugins.vim-repeat
        pkgs.vimPlugins.clever-f-vim
        pkgs.vimPlugins.vim-better-whitespace
        pkgs.vimPlugins.vim-sleuth
        pkgs.vimPlugins.vim-operator-user
        pkgs.vimPlugins.vim-operator-flashy
        pkgs.vimPlugins.vim-illuminate
        pkgs.vimPlugins.vim-argwrap
      ]
      ++
        map
          (plugin: {
            inherit plugin;
            optional = true;
          })
          [
            # Plugins for standalone Neovim
            pkgs.vimPlugins.hybrid-krompus-vim
            pkgs.vimPlugins.neovim-ranger

            pkgs.vimPlugins.denite-nvim
            pkgs.vimPlugins.editorconfig-nvim
            pkgs.vimPlugins.lightline-vim
            pkgs.vimPlugins.vim-commentary
            pkgs.vimPlugins.vim-css-color
            pkgs.vimPlugins.vim-fugitive
            pkgs.vimPlugins.vim-signature
            pkgs.vimPlugins.undotree

            pkgs.vimPlugins.ale
            pkgs.vimPlugins.vim-beancount
            pkgs.vimPlugins.vim-cpp-enhanced-highlight
            pkgs.vimPlugins.vim-javascript
            pkgs.vimPlugins.vim-jsx-pretty
            pkgs.vimPlugins.vim-nix
          ];
      programs.neovim.extraConfig = lib.readFile ../files/init.vim;

      xdg.dataFile."nvim/rplugin.vim".source = pkgs.runCommand "update-remote-plugins" { } ''
        # Neovim 0.13 creates its log directory under $HOME on startup
        export HOME=$TMPDIR
        NVIM_RPLUGIN_MANIFEST=$out timeout 5s ${lib.getExe config.programs.neovim.finalPackage} \
          --headless \
          -i NONE \
          -n \
          -u ${pkgs.writeText "init.lua" config.xdg.configFile."nvim/init.lua".text} \
          -c UpdateRemotePlugins \
          -c quit
      '';

      xdg.configFile."ranger/rc.conf".source = ../files/rc.conf;
      xdg.configFile."ranger/commands.py".source = ../files/commands.py;

      systemd.user.startServices = lib.mkIf hostPlatform.isLinux "sd-switch";

      programs.home-manager.enable = true;
    };
}
