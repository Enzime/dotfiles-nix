self: super: {
  terraform-providers =
    super.terraform-providers
    // (super.lib.mapAttrs
      (
        name: plugin:
        if super.terraform-providers ? ${name} then
          throw "terraform-providers.${name} already exists"
        else
          plugin
      )
      {
        valodim_desec = super.terraform-providers.mkProvider (
          let
            version = "0.6.1";
            owner = "Valodim";
            pname = "desec";
          in
          {
            inherit owner version;
            repo = "terraform-provider-${pname}";
            rev = "v${version}";
            hash = "sha256-+uOXwta9/Fq9SnW66HfgpIEGtc2qelfLYSIUdyAnmfY=";
            vendorHash = "sha256-z6J9ivGBk60y/ICGV2D4tQpBOz0y2O9lHDaqXy5zf1I=";
            provider-source-address = "registry.terraform.io/${owner}/${pname}";
            spdx = "MIT";
          }
        );
      }
    )
    // {
      go-gitea_gitea = super.terraform-providers.go-gitea_gitea.overrideAttrs (old: {
        # gitea.com needs a login for patches, except through its API
        patches = (old.patches or [ ]) ++ [
          (super.fetchpatch {
            name = "branch-protection-force-push.patch";
            url = "https://gitea.com/api/v1/repos/Enzime/terraform-provider-gitea/git/commits/c31021273943a20bb5a249aa563f56c494a1866c.patch";
            hash = "sha256-cDAoZGdKpc39R/J/C7BquCIdVAjRbti/Nd+pzQcHQzA=";
          })
        ];

        # Patch the vendored SDK so go.mod and vendorHash stay the same. Not in preBuild,
        # as that also runs for goModules before anything is vendored.
        postConfigure = (old.postConfigure or "") + ''
          chmod -R u+w vendor/code.gitea.io/sdk
          patch -p1 -d vendor/code.gitea.io/sdk < ${
            super.fetchpatch {
              name = "sdk-branch-protection-force-push.patch";
              url = "https://gitea.com/api/v1/repos/Enzime/go-sdk/git/commits/b85900dd20ab7e1fe6cc7d7a3b81f528c2d5bd6d.patch";
              hash = "sha256-qvXcRqFQafjGERrKNRlS4JbY3Zrw7wot8b58zdeXD04=";
            }
          }
        '';
      });
    };

  opentofu = super.opentofu.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      (super.fetchpatch {
        name = "fix-upgrade-with-nix.patch";
        url = "https://github.com/opentofu/opentofu/commit/99f8c6a9c2ec1a3b54fe39dee4c021984f9b5798.patch";
        hash = "sha256-H5IWpnBeIqgQXeVfcb+0b+EnMtjQyBhnN99EIP7zMLg=";
      })
    ];
  });
}
