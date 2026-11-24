{
  nixosModule =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      cfg = config.services.ddc-hotplug;

      ddc-hotplug = pkgs.callPackage ../packages/ddc-hotplug/package.nix { };
    in
    {
      options.services.ddc-hotplug.connectors = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule {
            options.input = lib.mkOption {
              type = lib.types.ints.u8;
              description = "Input source (VCP 0x60) the monitor uses for this machine, e.g. 15 (0x0f) for DisplayPort-1";
            };
          }
        );
        default = { };
        description = "DRM connectors (e.g. card1-DP-1) to force off while their monitor shows another input";
      };

      config = {
        boot.kernelModules = [ "i2c-dev" ];

        # Turns the synthetic uevents force_status sends into hotplug events.
        # Synthetic uevents can't set HOTPLUG=1 themselves, as the kernel
        # prefixes their variables with SYNTH_ARG_ (lib/kobject_uevent.c)
        services.udev.extraRules = ''
          ACTION=="change", SUBSYSTEM=="drm", ENV{SYNTH_ARG_HOTPLUG}=="1", ENV{HOTPLUG}="1"
        '';

        systemd.services.ddc-hotplug = {
          description = "Unplug monitors showing another input";
          wantedBy = [ "multi-user.target" ];
          # For amdgpu's trigger_hotplug, see ensure_edid
          wants = [ "sys-kernel-debug.mount" ];
          after = [ "sys-kernel-debug.mount" ];
          serviceConfig.ExecStart = "${lib.getExe ddc-hotplug} run ${
            lib.escapeShellArgs (
              lib.mapAttrsToList (name: { input }: "${name}=${toString input}") cfg.connectors
            )
          }";
          # Also runs if run crashed, so no connector is left forced off
          # and no GPU is left pinned
          serviceConfig.ExecStopPost = "${lib.getExe ddc-hotplug} restore ${lib.escapeShellArgs (lib.attrNames cfg.connectors)}";
          serviceConfig.RuntimeDirectory = "ddc-hotplug";
          # Keeps the saved runtime PM values if ExecStopPost fails to restore them
          serviceConfig.RuntimeDirectoryPreserve = "yes";
          serviceConfig.Restart = "on-failure";
          serviceConfig.RestartSec = 5;
        };
      };
    };
}
