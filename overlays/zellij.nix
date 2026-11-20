self: super: {
  zellij-unwrapped = super.zellij-unwrapped.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      (super.fetchpatch {
        name = "add-tmux-session-manager-keybinding.patch";
        url = "https://github.com/Enzime/zellij/commit/54a8d78a13c18b8fb5300255beb3acc298925ea4.patch";
        hash = "sha256-LdINt4oNAY36M7uj27Orc2H3+sbOy+Gxuwf89iad7Fk=";
        excludes = [ "**/*.snap" ];
      })
      (super.fetchpatch {
        name = "fix-tmux-ctrl-b-o-not-returning-to-normal-mode.patch";
        url = "https://github.com/Enzime/zellij/commit/85c9d42d6468ce5bdbc19b99d5fcf555249ac563.patch";
        hash = "sha256-NMjApNk1l3R2a3D5S+oIZLh0ZB00P8KElkwjolRLjyA=";
        excludes = [ "**/*.snap" ];
      })
      (super.fetchpatch {
        name = "fix-tmux-ctrl-b-space-not-returning-to-normal-mode.patch";
        url = "https://github.com/Enzime/zellij/commit/e44d385f4b3c580eafc2357d1ce948c862b171ba.patch";
        hash = "sha256-SbAfvZfCoiK/ab53EC5WvHtA5ppQGRHBUGX9aymyH/k=";
        excludes = [ "**/*.snap" ];
      })
    ];
  });
}
