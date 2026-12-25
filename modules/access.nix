# How this machine is reached once it is provisioned.
#
#   access.tailscale   tailnet + Tailscale SSH. Joins with a key issued for it, or a stored one (tailscale.nix), if it is ever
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
# The settings are fleet.access (options.nix): site.json for every machine, hosts.json per machine.
{
  config,
  lib,
  pkgs,
  hostSecretsFile,
  ...
}:
let
  cfg = config.fleet.access;
  stored = import ../lib/stored.nix { inherit lib; };

  provisionDir = "/var/lib/fleet-provision/tailcat";
  fallbackSecret = "tailcat-key-${config.networking.hostName}";

  adminKeys = lib.concatLists (
    lib.mapAttrsToList (_: u: lib.optionals u.admin u.sshKeys) config.fleet.users
  );
  adminKeysFile = pkgs.writeText "fleet-admin-authorized-keys" (
    lib.concatStringsSep "\n" adminKeys + "\n"
  );

  tailcat = lib.getExe pkgs.tailcat;
  login = pkgs.callPackage ../lib/tailcat-login.nix { };
  fallbackClients =
    lib.optional (cfg.tailcat.fleetClient != null) cfg.tailcat.fleetClient
    ++ cfg.tailcat.allowedClients;
  # No sandbox: a Tailcat SSH session is a child of its server, so it would inherit one, and
  # these sessions are root shells for provisioning and break-glass work (kexec, dmesg,
  # modprobe, the real /tmp). tailcat keeps its SSH host keys under $HOME, which a service
  # does not have.
  tailcatService.Environment = [ "HOME=/root" ];

in
{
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
          message = "Set access.tailcat.region in site.json (fleet set; `tailcat genkey --region=list`): every machine's Tailcat address is derived with it.";
        }
        {
          assertion = !cfg.tailcat.fallback || cfg.remote;
          message = "access.tailcat.fallback backs up remote access, but this machine is in-person only (no access.tailscale or access.ssh).";
        }
        {
          assertion = !cfg.tailcat.fallback || adminKeys != [ ];
          message = "access.tailcat.fallback logs in with the admin users' sshKeys; none are set in site.json.";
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
        serviceConfig = tailcatService // {
          ExecStart = pkgs.writeShellScript "fleet-tailcat-provision" ''
            exec ${tailcat} serve \
              --key=${provisionDir}/server.private.json \
              --allow="$(tr '\n' ',' < ${provisionDir}/allow | sed 's/,$//')" \
              --ssh-authorized-keys=${provisionDir}/authorized_keys \
              ssh -- ${login}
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
        # In the machine's own secrets, which no other machine can decrypt (`fleet sync` puts it
        # there). A repo not synced since that began still has it in the common ones.
        sopsFile = lib.mkIf (stored hostSecretsFile fallbackSecret) hostSecretsFile;
      };

      systemd.services.fleet-tailcat-fallback = {
        description = "Break-glass Tailcat access (started by the access watchdog only)";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = tailcatService // {
          ExecStart = lib.escapeShellArgs [
            tailcat
            "serve"
            "--key=/run/fleet-tailcat/fallback.private.json"
            "--allow=${lib.concatStringsSep "," fallbackClients}"
            "--ssh-authorized-keys=${adminKeysFile}"
            "ssh"
            "--"
            "${login}"
          ];
          Restart = "always";
          RestartSec = 5;
        };
      };

      # Every minute: if all remote paths have been down for fallbackAfter seconds, start the
      # fallback; once one has been back for as long, stop it again.
      systemd.services.fleet-access-watchdog = {
        description = "Start break-glass Tailcat access when every remote path is down";
        path = [
          config.services.tailscale.package
          pkgs.jq
          pkgs.iproute2
          pkgs.coreutils
          config.systemd.package
        ];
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
