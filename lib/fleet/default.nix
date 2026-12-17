# The `fleet` command, assembled by Nix.
#
#   fleet <command> <host> [options]  runs  nix run .#legacyPackages.<system>.fleet.hosts.<host>.<command>
#   fleet sync | tailcat-client       runs  nix run .#legacyPackages.<system>.fleet.<command>
#
# Each machine's programs are built from its configuration (host.nix) out of small steps
# (the other files here), so the procedure for a machine is decided by Nix, not at run time.
{
  pkgs,
  lib,
  system,
  nixosConfigurations,
  freshConfigs,
  hostNames,
  hasHostFile,
  admins,
  sopsConfig,
  installer,
  installerImage,
  wifiSecrets,
}:
let
  inherit (pkgs) writeShellApplication;
  call = pkgs.lib.callPackageWith (pkgs // steps // { inherit installer installerImage; });

  steps = rec {
    fleet-connect = call ./connect.nix { };
    fleet-derive = call ./derive.nix { };
    inherit (call ./on.nix { }) fleet-on fleet-wait;
    fleet-session = call ./session.nix { inherit fleet-connect; };
    fleet-provision = call ./provision.nix { inherit fleet-on; };
    fleet-switch = call ./switch.nix { inherit fleet-on fleet-wait fleet-provision; };
    fleet-record = call ./record.nix { inherit fleet-on; };
    fleet-handover = call ./handover.nix { inherit fleet-on; };
    fleet-verify = call ./verify.nix { inherit fleet-on; };
    fleet-cleanup = call ./cleanup.nix { inherit fleet-on; };
    fleet-activate = call ./activate.nix { inherit fleet-on; };
    fleet-image-identity = call ./image.nix { };
  };

  hosts = lib.genAttrs hostNames (
    name:
    call ./host.nix {
      inherit name system;
      steps = lib.attrValues steps;
      config = nixosConfigurations.${name}.config;
      freshLoader = freshConfigs.${name}.machine.boot.loader;
      hasInstallFacts = hasHostFile name "install.json";
    }
  );

  # What `fleet sync` derives per machine, decided by each machine's configuration.
  syncHosts = map (
    name:
    let
      c = nixosConfigurations.${name}.config;
      tc = c.access.tailcat;
    in
    lib.concatStringsSep " " [
      name
      (toString c.machine.identity.generation)
      (toString tc.generation)
      (if tc.region == null then "0" else toString tc.region)
      (if tc.fallback then "1" else "0")
    ]
  ) hostNames;

  # Fleet seed, each machine's public identity, .sops.yaml (declared in Nix:
  # fleetMeta.sopsConfig) and the secrets derived per machine.
  sync = writeShellApplication {
    name = "fleet-sync";
    runtimeInputs = [ steps.fleet-derive pkgs.sops pkgs.ssh-to-age pkgs.jq pkgs.git pkgs.coreutils pkgs.nix ];
    text = ''
      flake=''${FLEET_FLAKE:-$PWD}
      ${lib.optionalString (admins == [ ]) ''echo "fleet: set secrets.admins in site.nix (age-keygen -y ~/.config/sops/age/keys.txt)" >&2; exit 1''}
      seed=$flake/secrets/fleet.yaml common=$flake/secrets/common.yaml
      rt=$(mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/fleet.XXXXXX"); trap 'rm -rf "$rt"' EXIT
      track() { git -C "$flake" add --intent-to-add -- "$@"; }

      if [ ! -f "$seed" ]; then
        cat > "$flake/.sops.yaml" <<'EOF'
      ${sopsConfig}
      EOF
        printf 'seed: %s\n' "$(od -An -tx1 -N32 /dev/urandom | tr -d ' \n')" \
          | sops encrypt --filename-override "$seed" --input-type yaml --output-type yaml /dev/stdin > "$seed.new"
        mv "$seed.new" "$seed"; track "$seed" "$flake/.sops.yaml"
        echo "    ✓ created the fleet seed (secrets/fleet.yaml, admins only)" >&2
      fi

      while read -r host idgen tcgen region fallback; do
        id=$rt/$host; mkdir -p "$id"
        sops decrypt --extract '["seed"]' "$seed" | fleet-derive "$host" "$idgen" "$tcgen" "$region" "$id"
        pub=$id/ssh_host_ed25519_key.pub
        [ ! -f "$flake/extra/$host/etc/ssh/ssh_host_ed25519_key.pub" ] || pub=$flake/extra/$host/etc/ssh/ssh_host_ed25519_key.pub
        mkdir -p "$flake/hosts/$host"
        jq -n --arg ssh "$(cut -d' ' -f1-2 "$pub")" --arg age "$(ssh-to-age < "$pub")" '{ssh: $ssh, age: $age}' > "$id/identity.json"
        if ! cmp -s "$id/identity.json" "$flake/hosts/$host/identity.json"; then
          cp "$id/identity.json" "$flake/hosts/$host/identity.json"; track "$flake/hosts/$host/identity.json"
          echo "    ✓ recorded hosts/$host/identity.json" >&2
        fi
        if [ "$fallback" = 1 ]; then
          [ -f "$common" ] || { echo "fleet: $host has the Tailcat fallback on, but secrets/common.yaml does not exist yet (set-secret creates it)" >&2; exit 1; }
          jq -c . "$id/tailcat/server.private.json" | jq -Rs . | sops set --value-stdin "$common" "[\"tailcat-key-$host\"]"
        fi
      done <<'EOF'
      ${lib.concatStringsSep "\n" syncHosts}
      EOF

      # Who decrypts what, now that every identity is recorded (Nix declares it).
      nix eval --raw "$flake#fleetMeta.sopsConfig" > "$rt/sops.yaml"
      if ! cmp -s "$rt/sops.yaml" "$flake/.sops.yaml"; then
        cp "$rt/sops.yaml" "$flake/.sops.yaml"; track "$flake/.sops.yaml"
        for f in "$seed" "$common"; do
          [ ! -f "$f" ] || { sops updatekeys --yes "$f" >/dev/null 2>&1 && echo "    ✓ re-encrypted ''${f#"$flake"/}" >&2; }
        done
      fi

      # A missing Wi-Fi passphrase would leave a machine without a network after the install,
      # and the installer without its secrets. Key names are plain text in a sops file.
      need() {
        if [ ! -f "$common" ] || ! grep -q "^$1:" "$common"; then
          echo "fleet: Wi-Fi network ''${1#wifi-} has no passphrase: set-secret value $1" >&2; exit 1
        fi
      }
      ${lib.concatMapStrings (key: "need ${lib.escapeShellArg key}\n") wifiSecrets}
    '';
  };

  tailcat-client = writeShellApplication {
    name = "fleet-tailcat-client";
    runtimeInputs = [ pkgs.tailcat pkgs.gnugrep ];
    text = ''
      tailcat genkey --list 2>/dev/null | grep -qx client-default || tailcat genkey --client --key=client-default >/dev/null
      echo "Your Tailcat client key, for access.tailcat.allowedClients in site.nix:" >&2
      tailcat printpub
    '';
  };

  dispatcher = writeShellApplication {
    name = "fleet";
    text = ''
      usage() {
        cat >&2 <<'EOF'
      usage: fleet install   <host> [--via <route>] [--wait <seconds>] [--yes]
             fleet adopt     <host> [--via <route>] [--wait <seconds>] [--yes]
             fleet image     <host> --out <file>
             fleet connect   <host> [--via <route>] [--user <name>]
             fleet address   <host>
             fleet bootstrap <host>
             fleet sync
             fleet tailcat-client
      routes: tailscale:<name>  ssh:[user@]<address>[:port]  tailcat:<address>
      option: --flake <dir> (default: the current directory)
      EOF
        exit 2
      }
      args=()
      while [ $# -gt 0 ]; do
        case "$1" in
          --flake) FLEET_FLAKE=$(cd "$2" && pwd); shift ;;
          -h | --help) usage ;;
          *) args+=("$1") ;;
        esac
        shift
      done
      set -- "''${args[@]}"
      export FLEET_FLAKE=''${FLEET_FLAKE:-$PWD}
      at="$FLEET_FLAKE#legacyPackages.${system}.fleet"
      case "''${1:-}" in
        sync | tailcat-client) cmd=$1; shift; exec nix run "$at.$cmd" -- "$@" ;;
        install | adopt | image | connect | address | bootstrap)
          [ $# -ge 2 ] || usage
          cmd=$1 host=$2; shift 2
          # Sync first: the installer and the USB image embed the encrypted secrets, so a new
          # machine must already be a recipient when they are built (in the next step).
          case "$cmd" in install | adopt | image) nix run "$at.sync" ;; esac
          exec nix run "$at.hosts.\"$host\".$cmd" -- "$@" ;;
        *) usage ;;
      esac
    '';
  };
in
{
  inherit hosts sync tailcat-client dispatcher;
  steps = steps;
}
