let
  shared = {
    programs._1password-gui.enable = true;
    programs._1password.enable = true;
  };
in
{
  imports = [
    "graphical-minimal"
    "mpv"
  ];

  darwinModule =
    { pkgs, lib, ... }:
    {
      imports = [ shared ];

      environment.systemPackages = builtins.attrValues {
        inherit (pkgs)
          alt-tab-macos
          lume
          raycast
          scroll-reverser
          utm
          ;
      };

      launchd.user.agents.raycast = {
        command = ''"/Applications/Nix Apps/Raycast.app/Contents/MacOS/Raycast"'';
        serviceConfig.RunAtLoad = true;
      };

      # Keeps remapping the keyboards, but has to leave the mice alone ("Modify events" off
      # for 13991:43143, 13991:43144, 1133:45088 and 1133:45121) so Scroll Reverser sees
      # which mouse is scrolling instead of Karabiner's virtual one
      services.karabiner-elements.enable = true;

      # Reverses the mice's wheel while Natural Scrolling stays on for the trackpad. Its
      # settings are left to its own UI
      launchd.user.agents.scroll-reverser = {
        command = ''"/Applications/Nix Apps/Scroll Reverser.app/Contents/MacOS/Scroll Reverser"'';
        serviceConfig.RunAtLoad = true;
      };

      system.defaults.CustomUserPreferences."com.pilotmoon.scroll-reverser" = {
        SUAutomaticallyUpdate = false;
        SUEnableAutomaticChecks = false;
      };

      launchd.user.agents.alt-tab = {
        command = ''"/Applications/Nix Apps/AltTab.app/Contents/MacOS/AltTab"'';
        serviceConfig.RunAtLoad = true;
      };

      system.defaults.CustomUserPreferences."com.lwouis.alt-tab-macos" = {
        SUAutomaticallyUpdate = false;
        SUEnableAutomaticChecks = false;
        updatePolicy = 0;

        # Took a lot of debugging to figure this out
        # plutil -type hideSpaceNumberLabels ~/Library/Preferences/com.lwouis.alt-tab-macos.plist
        hideSpaceNumberLabels = "true";
        # Only show windows from current space
        spacesToShow = 1;
        # Only show windows from current screen
        screensToShow = 1;
        showWindowlessApps = 1;
        previewFocusedWindow = "true";
        menubarIcon = "3";
        # Don't override the shortcut until we're running Nixpkgs that supports
        # writing binary data
        # https://github.com/NixOS/nixpkgs/pull/518660
        holdShortcut =
          assert !lib ? mkPlistData;
          if (lib ? mkPlistData) then
            {
              secureData = lib.mkPlistData (
                "YnBsaXN0MDDUAQIDBAUGBwpYJHZlcnNpb25ZJGFyY2hpdmVyVCR0b3BYJG9i"
                + "amVjdHMSAAGGoF8QD05TS2V5ZWRBcmNoaXZlctEICVRyb290gAGmCwwZGhsc"
                + "VSRudWxs1g0ODxAREhMUFRQXGF1tb2RpZmllckZsYWdzXxAbY2hhcmFjdGVy"
                + "c0lnbm9yaW5nTW9kaWZpZXJzViRjbGFzc1pjaGFyYWN0ZXJzV2tleUNvZGVX"
                + "dmVyc2lvboAEgACABYAAgAOAAlExEf//EgAQAADSHR4fIFokY2xhc3NuYW1l"
                + "WCRjbGFzc2VzWlNSU2hvcnRjdXSiHyFYTlNPYmplY3QACAARABoAJAApADIA"
                + "NwBJAEwAUQBTAFoAYABtAHsAmQCgAKsAswC7AL0AvwDBAMMAxQDHAMkAzADR"
                + "ANYA4QDqAPUA+AAAAAAAAAIBAAAAAAAAACIAAAAAAAAAAAAAAAAAAAEB"
              );
              string = "⌘";
            }
          else
            null;
        startAtLogin = "false";

        exceptions = lib.generators.toJSON { } [
          {
            "bundleIdentifier" = "com.apple.finder";
            "hide" = "2";
            "ignore" = "0";
          }
          {
            "bundleIdentifier" = "com.apple.ScreenSharing";
            "hide" = "0";
            "ignore" = "2";
          }
          {
            "bundleIdentifier" = "com.utmapp.UTM";
            "hide" = "0";
            "ignore" = "2";
          }
          {
            "bundleIdentifier" = "com.apple.Terminal";
            "hide" = "2";
            "ignore" = "0";
          }
        ];
      };

      system.defaults.CustomUserPreferences."so.stencil.tern".ApplePressAndHoldEnabled = false;
    };

  nixosModule =
    { user, ... }:
    {
      imports = [ shared ];

      programs._1password-gui.polkitPolicyOwners = [ user ];
    };

  homeModule =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      inherit (pkgs.stdenv) hostPlatform;
      inherit (lib) optionalAttrs;
    in
    {
      home.packages = builtins.attrValues (
        {
          inherit (pkgs)
            bitwarden-desktop
            qalculate-gtk
            remmina
            signal-desktop
            ;
        }
        // optionalAttrs (!hostPlatform.isLinux || !hostPlatform.isAarch64) {
          # Works on every platform except `aarch64-linux`
          inherit (pkgs) spotify;
        }
      );

      home.activation.disableSpotifyUpdates = lib.mkIf hostPlatform.isDarwin (
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          SPOTIFY_UPDATE_DIR=~/Library/Application\ Support/Spotify/PersistentCache/Update
          if ! /usr/bin/stat -f "%Sf" "$SPOTIFY_UPDATE_DIR" 2> /dev/null | grep -q uchg; then
            rm -rf "$SPOTIFY_UPDATE_DIR"
            mkdir -p "$SPOTIFY_UPDATE_DIR"
            /usr/bin/chflags uchg "$SPOTIFY_UPDATE_DIR"
          fi
        ''
      );

      preservation.directories = [ ".config/1Password" ];

      programs.ghostty.enable = true;

      programs.vscode.package = pkgs.vscode;

      home.file.".ssh/config".text =
        let
          _1password-agent =
            if hostPlatform.isDarwin then
              "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
            else
              "~/.1password/agent.sock";
        in
        ''
          Match exec "test -z $SSH_CONNECTION"
            IdentityAgent "${_1password-agent}"
            ForwardAgent yes

          Host *
            ServerAliveInterval 120
        '';

      programs.firefox.profiles.base.isDefault = false;

      programs.firefox.profiles.personal = {
        id = 1;

        inherit (config.programs.firefox.profiles.base) settings;

        search = {
          inherit (config.programs.firefox.profiles.base.search)
            default
            engines
            force
            ;
        };

        extensions.packages = config.programs.firefox.profiles.base.extensions.packages ++ [
          pkgs.firefox-addons.bitwarden
          pkgs.firefox-addons.copy-selected-links
          pkgs.firefox-addons.masked-email-manager
          pkgs.firefox-addons.multi-account-containers
          pkgs.firefox-addons.old-reddit-redirect
          pkgs.firefox-addons.reddit-enhancement-suite
          pkgs.firefox-addons.sponsorblock
          pkgs.firefox-addons.tetrio-plus
          pkgs.firefox-addons.translate-web-pages
          pkgs.firefox-addons.tree-style-tab
          pkgs.firefox-addons.tst-wheel-and-double
          pkgs.firefox-addons.violentmonkey
        ];

        userChrome = ''
          /* Disable tab bar when using Tree Style Tabs panel is open
            https://github.com/piroor/treestyletab/wiki/Code-snippets-for-custom-style-rules#hide-horizontal-tabs-at-the-top-of-the-window-1349-1672-2147 */

          html#main-window body:has(#sidebar-box[sidebarcommand=treestyletab_piro_sakura_ne_jp-sidebar-action][checked=true]:not([hidden=true])) #TabsToolbar {
            visibility: collapse !important;
          }

          /* Hide header at the top of the Tree Style Tabs panel
            https://github.com/piroor/treestyletab/wiki/Code-snippets-for-custom-style-rules#hide-the-tree-style-tab-header-at-the-top-of-the-sidebar */

          #sidebar-box[sidebarcommand="treestyletab_piro_sakura_ne_jp-sidebar-action"] #sidebar-header {
            display: none;
          }
        '';
      };

      programs.firefox.profiles.work = {
        id = 2;

        inherit (config.programs.firefox.profiles.base) settings;

        search = {
          inherit (config.programs.firefox.profiles.base.search)
            default
            engines
            force
            ;
        };

        extensions.packages = config.programs.firefox.profiles.base.extensions.packages ++ [
          pkgs.firefox-addons.multi-account-containers
          pkgs.firefox-addons.open-url-in-container
        ];
      };
    };
}
