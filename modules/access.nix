# How this machine is reached once it is provisioned.
#
#   access.tailscale   tailnet + Tailscale SSH. Rejoins with the fleet auth key if it is ever
#                      logged out. The normal remote path.
#   access.ssh         OpenSSH, keys only (users' sshKeys). On the tailnet only, unless lan.
#   neither            in-person only: nothing listens for remote logins.
#
#   access.tailcat.provisioning
#                      a one-time Tailcat server that `fleet install`/`fleet adopt` use as a
#                      second way in while provisioning. Its key exists only on the machine
#                      until `fleet` has verified the access paths above, then it is deleted
#                      and the service never starts again.
#   access.tailcat.fallback
#                      opt-in break-glass: a dormant Tailcat server with a fixed address, started
#                      only when every remote path above has been down for `fallbackAfter`.
#
# Defaults come from `site.access` (fleet-wide); a host file can override any of them.
{ config, lib, pkgs, site, ... }:
let
  cfg = config.access;
  siteAccess = site.access or { };
  from = path: default: lib.attrByPath path default siteAccess;

  provisionDir = "/var/lib/fleet-provision/tailcat";
  fallbackSecret = "tailcat-key-${config.networking.hostName}";

  admins = lib.filterAttrs (_: u: u.admin or false) site.users;
  adminKeys = lib.concatLists (lib.mapAttrsToList (_: u: u.sshKeys or [ ]) admins);
  adminKeysFile = pkgs.writeText "fleet-admin-authorized-keys" (lib.concatStringsSep "\n" adminKeys + "\n");

  tailcat = lib.getExe pkgs.tailcat;
  fallbackClients = lib.optional (cfg.tailcat.fleetClient != null) cfg.tailcat.fleetClient ++ cfg.tailcat.allowedClients;
  hardening = {
    # Tailcat runs in userspace (no TUN device), but its SSH sessions are root shells, so it
    # runs as root. Keep the service itself on a short leash.
    PrivateTmp = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    LockPersonality = true;
  };
in
{
  options.machine.identity.generation = lib.mkOption {
    type = lib.types.ints.positive;
    default = 1;
    description = ''
      Bump to rotate this machine's identity key (derived from the fleet seed). The machine
      must then be reinstalled or re-adopted, and `fleet sync` re-encrypts the secrets.
    '';
  };

  options.access = {
    tailscale.enable = lib.mkOption {
      type = lib.types.bool;
      default = from [ "tailscale" "enable" ] true;
      description = "Reach this machine over the tailnet (Tailscale SSH).";
    };

    ssh = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = from [ "ssh" "enable" ] false;
        description = "Run OpenSSH (keys only, from the users' sshKeys).";
      };
      lan = lib.mkOption {
        type = lib.types.bool;
        default = from [ "ssh" "lan" ] false;
        description = "Also accept OpenSSH on the local network, not only on the tailnet.";
      };
    };

    tailcat = {
      provisioning = lib.mkOption {
        type = lib.types.bool;
        default = from [ "tailcat" "provisioning" ] true;
        description = ''
          Allow `fleet` to keep a one-time Tailcat server running on this machine until it has
          verified the other access paths. The key is uploaded by `fleet`, never stored in this
          repo, and deleted after verification.
        '';
      };
      fallback = lib.mkOption {
        type = lib.types.bool;
        default = from [ "tailcat" "fallback" ] false;
        description = ''
          Keep a dormant Tailcat server that starts only when every remote access path has been
          down for `fallbackAfter`. Its key is the sops secret `tailcat-key-<hostname>`.
        '';
      };
      fallbackAfter = lib.mkOption {
        type = lib.types.ints.positive;
        default = from [ "tailcat" "fallbackAfter" ] 600;
        description = "Seconds every remote path must be down (or back up) before the fallback starts (or stops).";
      };
      region = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = from [ "tailcat" "region" ] null;
        example = 301;
        description = ''
          The Tailcat relay region baked into every machine's address (`tailcat genkey
          --region=list` lists them). Fixed, so a machine's address never changes.
        '';
      };
      generation = lib.mkOption {
        type = lib.types.ints.positive;
        default = from [ "tailcat" "generation" ] 1;
        description = "Bump to rotate this machine's Tailcat key (and so its address).";
      };
      allowedClients = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = from [ "tailcat" "allowedClients" ] [ ];
        example = [ "nodekey:0123abcd..." ];
        description = ''
          Extra Tailcat client public keys allowed to connect. Not needed for `fleet`: it
          connects with the fleet's own client key (fleetClient), derived from the fleet seed.
        '';
      };
      fleetClient = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        internal = true;
        description = "The fleet's Tailcat client public key, from hosts/<name>/identity.json (set by mkFleet).";
      };
    };

    deployUser = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = site.deployUser;
      description = "The admin account `fleet` and Colmena log in as (site.deployUser).";
    };

    remote = lib.mkOption {
      type = lib.types.bool;
      readOnly = true;
      default = cfg.tailscale.enable || cfg.ssh.enable;
      description = "Whether any remote access path is enabled (false: in-person only).";
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = !(cfg.ssh.enable && !cfg.ssh.lan && !cfg.tailscale.enable);
          message = "access.ssh is tailnet-only (lan = false) but access.tailscale is off, so nothing could reach it. Enable one of them.";
        }
        {
          assertion = !cfg.tailcat.fallback || fallbackClients != [ ];
          message = "access.tailcat.fallback needs this machine's identity recorded (hosts/<name>/identity.json, written by fleet install/image), so only the fleet's client can connect.";
        }
        {
          assertion = !(cfg.tailcat.provisioning || cfg.tailcat.fallback) || cfg.tailcat.region != null;
          message = "Set access.tailcat.region in site.nix (`tailcat genkey --region=list`): every machine's Tailcat address is derived with it.";
        }
        {
          assertion = !cfg.tailcat.fallback || cfg.remote;
          message = "access.tailcat.fallback backs up remote access, but this machine is in-person only (no access.tailscale or access.ssh).";
        }
        {
          assertion = !cfg.tailcat.fallback || adminKeys != [ ];
          message = "access.tailcat.fallback logs in with the admin users' sshKeys; none are set in site.nix.";
        }
      ];
    }

    # ── One-time provisioning server ─────────────────────────────────────────
    # Starts only while `fleet` has left a key here. `fleet` deletes the directory once the
    # access paths are verified; after that this unit never starts again.
    (lib.mkIf cfg.tailcat.provisioning {
      systemd.services.fleet-tailcat-provision = {
        description = "One-time Tailcat access for provisioning (removed by fleet after verification)";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        # `fleet` may have started the same server before activation; take over from it.
        conflicts = [ "fleet-tailcat-provision-pre.service" ];
        unitConfig.ConditionPathExists = "${provisionDir}/server.private.json";
        serviceConfig = hardening // {
          ExecStart = pkgs.writeShellScript "fleet-tailcat-provision" ''
            exec ${tailcat} serve \
              --key=${provisionDir}/server.private.json \
              --allow="$(tr '\n' ',' < ${provisionDir}/allow | sed 's/,$//')" \
              --ssh-authorized-keys=${provisionDir}/authorized_keys \
              ssh
          '';
          Restart = "always";
          RestartSec = 5;
        };
      };
    })

    # ── Dormant break-glass server ───────────────────────────────────────────
    (lib.mkIf cfg.tailcat.fallback {
      sops.secrets.${fallbackSecret} = {
        # tailcat wants a *.private.json path.
        path = "/run/fleet-tailcat/fallback.private.json";
      };

      systemd.services.fleet-tailcat-fallback = {
        description = "Break-glass Tailcat access (started by the access watchdog only)";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = hardening // {
          ExecStart = lib.escapeShellArgs [
            tailcat
            "serve"
            "--key=/run/fleet-tailcat/fallback.private.json"
            "--allow=${lib.concatStringsSep "," fallbackClients}"
            "--ssh-authorized-keys=${adminKeysFile}"
            "ssh"
          ];
          Restart = "always";
          RestartSec = 5;
        };
      };

      # Every minute: if all remote paths have been down for fallbackAfter seconds, start the
      # fallback; once one has been back for as long, stop it again.
      systemd.services.fleet-access-watchdog = {
        description = "Start break-glass Tailcat access when every remote path is down";
        path = [ config.services.tailscale.package pkgs.jq pkgs.iproute2 pkgs.coreutils config.systemd.package ];
        serviceConfig.Type = "oneshot";
        script = ''
          state=/run/fleet-access-watchdog
          mkdir -p "$state"
          now=$(date +%s)

          healthy=no
          ${lib.optionalString cfg.tailscale.enable ''
            if tailscale status --json 2>/dev/null | jq -e '.BackendState == "Running" and .Self.Online == true' >/dev/null; then
              healthy=yes
            fi
          ''}
          ${lib.optionalString (cfg.ssh.enable && cfg.ssh.lan) ''
            if systemctl -q is-active sshd.service && [ -n "$(ip route show default)" ]; then
              healthy=yes
            fi
          ''}

          # Remember since when the current condition holds.
          if [ "$(cat "$state/condition" 2>/dev/null)" != "$healthy" ]; then
            echo "$healthy" > "$state/condition"
            echo "$now" > "$state/since"
          fi
          since=$(cat "$state/since")
          if [ $((now - since)) -lt ${toString cfg.tailcat.fallbackAfter} ]; then
            exit 0
          fi

          if [ "$healthy" = no ] && ! systemctl -q is-active fleet-tailcat-fallback.service; then
            echo "every remote access path down for $((now - since))s: starting Tailcat fallback"
            systemctl start fleet-tailcat-fallback.service
          elif [ "$healthy" = yes ] && systemctl -q is-active fleet-tailcat-fallback.service; then
            echo "remote access back for $((now - since))s: stopping Tailcat fallback"
            systemctl stop fleet-tailcat-fallback.service
          fi
        '';
      };
      systemd.timers.fleet-access-watchdog = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "2min";
          OnUnitActiveSec = "1min";
        };
      };
    })
  ];
}
