# The tailnet. A machine joins with an auth key, which it uses once: `fleet` carries its state
# over from the installer, so a provisioned machine keeps its tailnet identity. The key is
#
#   issued   by default: `fleet install`, `adopt` and `image` have Tailscale issue one for this
#            machine alone (lib/fleet/authkey.nix) and put it in /var/lib/fleet-tailscale. It is deleted once
#            used. Should the machine ever be removed from the tailnet: `fleet rejoin <name>`
#   stored   if there is a tailscale-auth-key among the machine's own secrets, or the fleet's
{
  config,
  lib,
  pkgs,
  secretsFile,
  hostSecretsFile,
  ...
}:
let
  stored = import ../lib/stored.nix { inherit lib; };
  own = stored hostSecretsFile "tailscale-auth-key";
  hasKey = own || stored secretsFile "tailscale-auth-key";
  issued = "/var/lib/fleet-tailscale/auth-key";
in
lib.mkIf config.fleet.access.tailscale.enable (
  lib.mkMerge [
    {
      services.tailscale = {
        enable = true;
        authKeyFile = if hasKey then config.sops.secrets.tailscale-auth-key.path else issued;
        # Tailscale SSH: log in with your tailnet identity, governed by your ACLs.
        extraUpFlags = [ "--ssh" ];
        extraSetFlags = [ "--ssh" ];
        openFirewall = true; # UDP 41641, for direct (non-relayed) connections
        useRoutingFeatures = "client";
      };
    }
    (lib.mkIf hasKey {
      sops.secrets.tailscale-auth-key.sopsFile = lib.mkIf own hostSecretsFile;
    })
    (lib.mkIf (!hasKey) {
      systemd.services.tailscaled-autoconnect = {
        # No key is waiting: it has joined already, and there is nothing to do.
        unitConfig.ConditionPathExists = issued;
        serviceConfig.ExecStartPost = "${pkgs.coreutils}/bin/rm -f ${issued}";
      };
    })
  ]
)
