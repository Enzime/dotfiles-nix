{ config, ... }:

{
  terraform.required_providers.gitea.source = "go-gitea/gitea";

  data.onepassword_item.gitea-token = {
    vault = "r3fgka56ukyvdslqp3jxc37e3q";
    uuid = "fb55yuczlmjeagcb2eimojw7fe";
  };

  data.onepassword_item.gitea-hyperbot = {
    vault = "r3fgka56ukyvdslqp3jxc37e3q";
    uuid = "rksshwyyo6zxzpb26ky25hcizu";
  };

  provider.gitea = [
    {
      base_url = "https://git.clan.lol";
      token = config.data.onepassword_item.gitea-token "credential";
    }
    {
      alias = "hyperbot";
      base_url = "https://git.clan.lol";
      username = "hyperbot";
      password = config.data.onepassword_item.gitea-hyperbot "password";
    }
  ];

  resource.gitea_token.hyperbot = {
    provider = "gitea.hyperbot";
    name = "terraform";
    scopes = [
      "write:repository"
      "read:user"
    ];
  };

  data.onepassword_item.github-ro = {
    vault = "r3fgka56ukyvdslqp3jxc37e3q";
    title = "GitHub readonly PAT";
  };

  resource.gitea_repository_branch_protection.hyperconfig-main = {
    username = "Enzime";
    name = "hyperconfig";
    rule_name = "main";
    enable_push = false;
    merge_whitelist_users = [ "Enzime" ];
    block_merge_on_rejected_reviews = true;
    block_admin_merge_override = true;
    status_check_patterns = [
      "buildbot/nix-eval"
      "buildbot/nix-build"
      "gitea-mq"
    ];
  };

  resource.gitea_repository_branch_protection.hyperconfig-next-staging = {
    username = "Enzime";
    name = "hyperconfig";
    rule_name = "next-staging";
    enable_push = true;
    push_whitelist_users = [ "hyperbot" ];
    enable_force_push = true;
    force_push_allowlist_users = [ "hyperbot" ];
    block_merge_on_rejected_reviews = true;
    block_admin_merge_override = true;
    status_check_patterns = [
      "buildbot/nix-eval"
      "buildbot/nix-build"
      "gitea-mq"
    ];
  };

  # Squashed copy of next-staging, a PR merged here would be overwritten
  resource.gitea_repository_branch_protection.hyperconfig-next = {
    username = "Enzime";
    name = "hyperconfig";
    rule_name = "next";
    enable_push = true;
    push_whitelist_users = [ "hyperbot" ];
    enable_force_push = true;
    force_push_allowlist_users = [ "hyperbot" ];
    merge_whitelist_users = [ "hyperbot" ];
    block_merge_on_rejected_reviews = true;
    block_admin_merge_override = true;
    status_check_patterns = [
      "buildbot/nix-eval"
      "buildbot/nix-build"
      "gitea-mq"
    ];
  };

  resource.gitea_repository_collaborator.hyperconfig-hyperbot = {
    owner = "Enzime";
    repo = "hyperconfig";
    username = "hyperbot";
    permission = "write";
  };

  resource.gitea_repository_actions_secret.hyperbot-gitea-token = {
    repository_owner = "enzime";
    repository = "hyperconfig";
    secret_name = "HYPERBOT_GITEA_TOKEN";
    secret_value = config.resource.gitea_token.hyperbot "token";
  };

  resource.gitea_repository_actions_secret.hyperbot-github-token = {
    repository_owner = "enzime";
    repository = "hyperconfig";
    secret_name = "HYPERBOT_GITHUB_TOKEN";
    secret_value = config.data.onepassword_item.github-ro "credential";
  };
}
