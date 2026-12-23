# The `fleet` command, assembled by Nix.
#
#   fleet <command> <host> [options]  runs  nix run .#legacyPackages.<system>.fleet.hosts.<host>.<command>
#   fleet sync                        runs  nix run .#legacyPackages.<system>.fleet.<command>
#   fleet [<journey>] [name=value]    the guided workflow: mkFleet wraps this command with
#                                     the guide (lib/guide.nix)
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
  installer,
  installerImage,
  sopsConfigFile,
  agePlugins,
  exports,
  colmena,
  machines,
  remoteHosts,
  openHosts,
}:
let
  inherit (pkgs) writeShellApplication;
  call = pkgs.lib.callPackageWith (pkgs // steps // { inherit installer installerImage; });

  steps = rec {
    fleet-connect = call ./connect.nix { };
    fleet-derive = call ./derive.nix { };
    inherit (call ./on.nix { }) fleet-on fleet-wait;
    fleet-session = call ./session.nix { inherit fleet-connect fleet-derive agePlugins; };
    fleet-provision = call ./provision.nix { inherit fleet-on; };
    fleet-switch = call ./switch.nix { inherit fleet-on fleet-provision; };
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
      inherit name system colmena;
      inherit (machines.${name}) kind rel sealed;
      export = exports.${name};
      steps = lib.attrValues steps;
      config = nixosConfigurations.${name}.config;
      freshLoader = freshConfigs.${name}.fleet.boot.loader;
      hasInstallFacts = hasHostFile name "install.json";
    }
  );

  # What `fleet sync` derives per machine, decided by each machine's configuration.
  syncHosts = map (
    name:
    let
      c = nixosConfigurations.${name}.config.fleet;
      tc = c.access.tailcat;
    in
    lib.concatStringsSep " " [
      name
      (toString c.identity.generation)
      (toString tc.generation)
      (if tc.region == null then "0" else toString tc.region)
      (if tc.fallback then "1" else "0")
      machines.${name}.rel
    ]
  ) hostNames;

  # Run by `fleet` before install, adopt and image: the fleet seed (random, created once, kept
  # encrypted to the admins), each machine's public identity, and the secrets re-encrypted to it.
  sync = writeShellApplication {
    name = "fleet-sync";
    runtimeInputs = [
      steps.fleet-derive
      pkgs.sops
      pkgs.ssh-to-age
      pkgs.jq
      pkgs.git
      pkgs.coreutils
      pkgs.nix
    ]
    ++ agePlugins;
    runtimeEnv.SOPS_CONFIG = sopsConfigFile;
    text = ''
      flake=''${FLEET_FLAKE:-$PWD}
      # A runtime test, not a baked-in `exit`: shellcheck would call the rest unreachable.
      admins=${toString (builtins.length admins)}
      if [ "$admins" -eq 0 ]; then
        echo "fleet: set secrets.admins in site.json (fleet set), your age recipient: age1..." >&2
        exit 1
      fi
      seed=$flake/secrets/fleet.yaml common=$flake/secrets/common.yaml
      rt=$(mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/fleet.XXXXXX"); trap 'rm -rf "$rt"' EXIT
      track() { git -C "$flake" add --intent-to-add -- "$@"; }

      if [ ! -f "$seed" ]; then
        printf 'seed: %s\n' "$(od -An -tx1 -N32 /dev/urandom | tr -d ' \n')" \
          | sops encrypt --filename-override "$seed" --input-type yaml --output-type yaml /dev/stdin > "$seed.new"
        mv "$seed.new" "$seed"; track "$seed"
        echo "    ✓ created the fleet seed (secrets/fleet.yaml, admins only)" >&2
      fi

      while read -r host idgen tcgen region fallback rel; do
        id=$rt/$host; mkdir -p "$id"
        sops decrypt --extract '["seed"]' "$seed" | fleet-derive "$host" "$idgen" "$tcgen" "$region" "$id"
        pub=$id/ssh_host_ed25519_key.pub
        mkdir -p "$flake/$rel"
        jq -n --arg ssh "$(cut -d' ' -f1-2 "$pub")" --arg age "$(ssh-to-age < "$pub")" \
          --arg tailcat "$(cat "$id/tailcat/client.pub")" '{ssh: $ssh, age: $age, tailcatClient: $tailcat}' > "$id/identity.json"
        if ! cmp -s "$id/identity.json" "$flake/$rel/identity.json"; then
          cp "$id/identity.json" "$flake/$rel/identity.json"; track "$flake/$rel/identity.json"
          echo "    ✓ recorded $rel/identity.json" >&2
        fi
        if [ "$fallback" = 1 ]; then
          [ -f "$common" ] || { echo "fleet: $host has the Tailcat fallback on, but secrets/common.yaml does not exist yet (set-secret creates it)" >&2; exit 1; }
          jq -c . "$id/tailcat/server.private.json" | jq -Rs . | sops set --value-stdin "$common" "[\"tailcat-key-$host\"]"
        fi
      done <<'EOF'
      ${lib.concatStringsSep "\n" syncHosts}
      EOF

      # Who decrypts what, now that every identity is recorded (Nix declares it).
      nix eval --raw "$flake#legacyPackages.${system}.fleet.sopsConfig" > "$rt/sops.yaml"
      for f in "$seed" "$common"; do
        [ -f "$f" ] || continue
        if ! out=$(SOPS_CONFIG=$rt/sops.yaml sops updatekeys --yes "$f" 2>&1); then echo "$out" >&2; exit 1; fi
        case "$out" in *"synced with new keys"*) echo "    ✓ re-encrypted ''${f#"$flake"/}" >&2 ;; esac
      done
    '';
  };

  dispatcher = writeShellApplication {
    name = "fleet";
    runtimeInputs = [
      pkgs.nix
      colmena
    ];
    text = ''
      usage() {
        cat >&2 <<'EOF'
      usage: fleet install   <host> [--via <route>] [--wait <seconds>] [--yes]
             fleet adopt     <host> [--via <route>] [--wait <seconds>] [--yes]
             fleet deploy    [<host>...] [--via <route>]  (all the installed machines the fleet keeps configuring)
             fleet hardware  <host> [--via <route>]   record its hardware again
             fleet fetch     <host> [--via <route>]   copy its own files (/etc/nixos) into the repo
             fleet export    <host> --out <dir>       its /etc/nixos, as install and deploy send it
             fleet image     <host> --out <file>
             fleet connect   <host> [--via <route>] [--user <name>]
             fleet address   <host>
             fleet bootstrap <host>
             fleet sync      (install, adopt and image run it; see the docs for when else)
             fleet [<journey>] [name=value]  guided (docs/reference/fleet-guided.md)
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
      # Your age key, where sops looks for it: SOPS_AGE_KEY_FILE, or sops's own default file.
      if [ -z "''${SOPS_AGE_KEY_FILE:-}''${SOPS_AGE_KEY:-}" ] && [ ! -f "''${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/keys.txt" ]; then
        echo "fleet: no age key: set SOPS_AGE_KEY_FILE to your age key file (sops's standard variable)" >&2
        exit 1
      fi
      at="$FLEET_FLAKE#legacyPackages.${system}.fleet"
      case "''${1:-}" in
        sync) shift; exec nix run "$at.sync" -- "$@" ;;
        deploy)
          # Sealed machines all at once (Colmena); the others one by one: each builds itself.
          # --via ROUTE: how to reach the open machines named (Colmena reaches sealed ones itself).
          shift
          sealed=(${toString remoteHosts}) open=(${toString openHosts})
          names=() pass=()
          while [ $# -gt 0 ]; do
            case $1 in
              --via) [ $# -ge 2 ] || usage; pass+=("$1" "$2"); shift 2 ;;
              --via=*) pass+=("$1"); shift ;;
              -*) usage ;;
              *) IFS=', ' read -ra more <<<"$1"; names+=("''${more[@]}"); shift ;;
            esac
          done
          if [ ''${#names[@]} -eq 0 ]; then on=("''${sealed[@]}" "''${open[@]}"); else on=("''${names[@]}"); fi
          [ ''${#on[@]} -gt 0 ] || { echo "fleet: no machine to deploy: none is installed yet (or reachable remotely)" >&2; exit 1; }
          col=() rest=()
          for h in "''${on[@]}"; do
            case " ''${sealed[*]} " in *" $h "*) col+=("$h") ;; *) rest+=("$h") ;; esac
          done
          if [ ''${#col[@]} -gt 0 ] && [ ''${#pass[@]} -gt 0 ]; then
            echo "fleet: --via is for open machines; Colmena reaches ''${col[*]} on their own route" >&2
            exit 1
          fi
          if [ ''${#col[@]} -gt 0 ]; then
            echo "==> Deploying the sealed machines: ''${col[*]}" >&2
            (cd "$FLEET_FLAKE" && colmena apply --on "$(IFS=,; echo "''${col[*]}")")
          fi
          for h in "''${rest[@]}"; do nix run "$at.hosts.\"$h\".deploy" -- "''${pass[@]}"; done ;;
        export)
          [ $# -ge 2 ] || usage
          host=$2; shift 2
          exec nix run "$at.hosts.\"$host\".export" -- "$@" ;;
        hardware | fetch | install | adopt | image | connect | address | bootstrap)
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
  inherit
    hosts
    sync
    dispatcher
    steps
    ;
}
