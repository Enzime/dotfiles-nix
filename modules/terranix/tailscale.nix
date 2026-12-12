{ config, ... }:

let
  phi-nixos = config.data.tailscale_device.phi-nixos "node_id";
in
{
  data.tailscale_device.phi-nixos.hostname = "phi-nixos";

  import = [
    {
      to = "tailscale_acl.tailnet";
      id = "acl";
    }
    {
      to = "tailscale_dns_configuration.tailnet";
      id = "dns_configuration";
    }
    {
      to = "tailscale_tailnet_settings.tailnet";
      id = "tailnet_settings";
    }
    {
      to = "tailscale_device_key.phi-nixos";
      id = phi-nixos;
    }
    {
      to = "tailscale_device_subnet_routes.phi-nixos";
      id = phi-nixos;
    }
  ];

  resource.tailscale_acl.tailnet.acl = builtins.readFile ./tailscale/policy.hujson;

  resource.tailscale_dns_configuration.tailnet = {
    override_local_dns = true;
    nameservers = [
      {
        address = "1.1.1.1";
      }
    ];
  };

  resource.tailscale_tailnet_settings.tailnet = {
    acls_externally_managed_on = false;
    devices_approval_on = true;
    users_approval_on = true;
  };

  resource.tailscale_device_key.phi-nixos = {
    device_id = phi-nixos;
    key_expiry_disabled = true;
  };

  # Exit node
  resource.tailscale_device_subnet_routes.phi-nixos = {
    device_id = phi-nixos;
    routes = [
      "0.0.0.0/0"
      "::/0"
    ];
  };
}
