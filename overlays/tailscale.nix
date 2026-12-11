self: super: {
  tailscale = super.tailscale.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      (super.fetchpatch {
        name = "support-exit-nodes-on-macos.patch";
        url = "https://github.com/Enzime/tailscale/commit/f417eda370d18792894d336cf1ee576a372cfc85.patch";
        hash = "sha256-JusxAIQ72Uqn6OMcA6xFn8OEqNLrmGZxoDQU6CBPLVs=";
      })
      # With Override local DNS, macOS drops the tailnet search domain, so short
      # names like `gaia` stop resolving
      # https://github.com/tailscale/tailscale/pull/21795
      (super.fetchpatch {
        name = "macos-preserve-search-domains-with-global-dns.patch";
        url = "https://github.com/tailscale/tailscale/commit/2687e058f2733cfaded24c5a3af6bea9dfaa791d.patch";
        hash = "sha256-cSsA5cty4nIaYyrIb8h7JEzCEx6Nx8CtcO7Xm34jEQY=";
      })
    ];
  });
}
