{
  config,
  self',
  lib,
  ...
}:

{
  terraform.backend.s3 = {
    endpoints.s3 = "https://s3.us-west-001.backblazeb2.com";
    bucket = "enzime-dotfiles-tf-state";
    key = "tofu.tfstate";
    region = "us-west-001";

    skip_credentials_validation = true;
    skip_region_validation = true;
    skip_metadata_api_check = true;
    skip_requesting_account_id = true;
    skip_s3_checksum = true;

    skip_bucket_root_access = true;
    skip_bucket_enforced_tls = true;
    skip_bucket_ssencryption = true;
    skip_bucket_public_access_blocking = true;
  };

  terraform.encryption = {
    key_provider.external.passphrase.command = [
      (lib.getExe self'.packages.provide-tf-passphrase)
      "op://r3fgka56ukyvdslqp3jxc37e3q/kiom34wo2fhb22trdl63nyvsxm/password"
    ];
    key_provider.external.passphrase_v2.command = [
      (lib.getExe self'.packages.provide-tf-passphrase)
      "op://trimcmujfu5fjcx5u4u752yk2i/vypzodnwv4hkovxn3nu5u5nuuu/password"
    ];

    key_provider.pbkdf2.state_encryption_password = {
      chain = lib.tf.ref "key_provider.external.passphrase";
    };
    key_provider.pbkdf2.state_encryption_password_v2 = {
      chain = lib.tf.ref "key_provider.external.passphrase_v2";
    };

    method.aes_gcm.encryption_method.keys = lib.tf.ref "key_provider.pbkdf2.state_encryption_password";
    method.aes_gcm.encryption_method_v2.keys = lib.tf.ref "key_provider.pbkdf2.state_encryption_password_v2";

    state.enforced = true;
    state.method = "method.aes_gcm.encryption_method_v2";
    state.fallback.method = "method.aes_gcm.encryption_method";

    plan.enforced = true;
    plan.method = "method.aes_gcm.encryption_method_v2";
    plan.fallback.method = "method.aes_gcm.encryption_method";
  };

  terraform.required_providers.local.source = "hashicorp/local";
  terraform.required_providers.onepassword.source = "1Password/onepassword";
  terraform.required_providers.tailscale.source = "tailscale/tailscale";
  terraform.required_providers.tls.source = "hashicorp/tls";

  # v3 authenticates through the 1Password desktop app's SDK integration and takes the account
  # name (shown at the top of the app's sidebar) or ID rather than the sign-in address.
  provider.onepassword.account = "Our Family";

  data.onepassword_item.tailscale-oauth-client = {
    vault = "r3fgka56ukyvdslqp3jxc37e3q";
    title = "Tailscale OAuth client";
  };

  provider.tailscale.oauth_client_id = config.data.onepassword_item.tailscale-oauth-client "username";
  provider.tailscale.oauth_client_secret = config.data.onepassword_item.tailscale-oauth-client "password";

  resource.tailscale_oauth_client.terraform = {
    description = "Terraform";
    scopes = [ "all" ];

    lifecycle.create_before_destroy = true;
  };

  resource.onepassword_item.tailscale-oauth-client = {
    vault = "r3fgka56ukyvdslqp3jxc37e3q";
    title = "Tailscale OAuth client";
    # They only support reading API Credentials from the Terraform provider
    category = "login";
    username = config.resource.tailscale_oauth_client.terraform "id";
    password = config.resource.tailscale_oauth_client.terraform "key";
  };

  resource.tls_private_key.ssh_deploy_key = {
    algorithm = "ED25519";
  };

  resource.local_sensitive_file.ssh_deploy_key = {
    filename = "${lib.tf.ref "path.module"}/.terraform-deploy-key";
    file_permission = "600";
    content = config.resource.tls_private_key.ssh_deploy_key "private_key_openssh";
  };
}
