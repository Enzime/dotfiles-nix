{ config, ... }:

{
  terraform.required_providers.b2.source = "Backblaze/b2";

  data.onepassword_item.backblaze = {
    vault = "r3fgka56ukyvdslqp3jxc37e3q";
    uuid = "vmbwyxt3zk3krbvc5k6dhpxajq";
  };

  provider.b2.application_key_id = config.data.onepassword_item.backblaze "username";
  provider.b2.application_key = config.data.onepassword_item.backblaze "credential";

  resource.b2_bucket.restic = {
    bucket_name = "enzime-restic";
    bucket_type = "allPrivate";
  };
}
