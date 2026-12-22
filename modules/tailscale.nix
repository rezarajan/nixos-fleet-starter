{ config, lib, ... }:
lib.mkIf config.fleet.access.tailscale.enable {
  services.tailscale = {
    enable = true;
    # Joins the tailnet on first boot with a pre-authorised key; no one has to log in.
    # The key is only used while the machine is not enrolled: `fleet` carries the node's
    # state over from the installer, so a provisioned machine keeps its tailnet identity.
    authKeyFile = config.sops.secrets.tailscale-auth-key.path;
    # Tailscale SSH: log in with your tailnet identity, governed by your ACLs.
    extraUpFlags = [ "--ssh" ];
    extraSetFlags = [ "--ssh" ];
    openFirewall = true; # UDP 41641, for direct (non-relayed) connections
    useRoutingFeatures = "client";
  };
  sops.secrets.tailscale-auth-key = { };
}
