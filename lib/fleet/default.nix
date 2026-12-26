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
  factory, # installer/default.nix: the catalogue of extensions
  installers, # { kexec, image, pxe, schematic }: by architecture, for a machine that is not in the fleet yet
  hostInstallers, # each machine's, with the extensions it asks for
  site,
  pkgsFor,
  systemOf,
  sopsConfigFile,
  agePlugins,
  exports,
  machines,
  isReady,
  identityOf,
}:
let
  inherit (pkgs) writeShellApplication;
  # The steps for machines of one architecture: what they put on a machine and run there (the
  # installer, Tailcat) is of its architecture, and the rest of this computer's.
  stepsFor = lib.genAttrs [ "x86_64-linux" "aarch64-linux" ] (s: mkSteps s installers.${s});
  steps = stepsFor.${system};
  call = lib.callPackageWith (pkgs // steps);
  mkSteps =
    targetSystem: installer:
    let
      call = lib.callPackageWith (
        pkgs
        // {
          inherit targetSystem;
          targetPkgs = pkgsFor targetSystem;
          installer = installer.kexec;
          installerImage = installer.image;
          installerPxe = installer.pxe;
        }
      );
    in
    rec {
      fleet-connect = call ./connect.nix { };
      fleet-direct = call ./direct.nix { };
      fleet-derive = call ./derive.nix { };
      inherit (call ./on.nix { }) fleet-on fleet-wait;
      fleet-authkey = call ./authkey.nix { inherit agePlugins; };
      fleet-session = call ./session.nix { inherit fleet-connect fleet-derive agePlugins; };
      fleet-provision = call ./provision.nix { inherit fleet-on; };
      fleet-carry = call ./carry.nix { inherit agePlugins; };
      fleet-switch = call ./switch.nix {
        inherit
          fleet-on
          fleet-wait
          fleet-provision
          fleet-carry
          ;
      };
      fleet-probe = call ./probe.nix { inherit fleet-on; };
      fleet-install = call ./install.nix { inherit fleet-on fleet-probe; };
      fleet-record = call ./record.nix { inherit fleet-on; };
      fleet-verify = call ./verify.nix { inherit fleet-on; };
      fleet-cleanup = call ./cleanup.nix { inherit fleet-on; };
      fleet-activate = call ./activate.nix { inherit fleet-on; };
      fleet-image-identity = call ./image.nix { inherit fleet-carry; };
    };

  hosts = lib.genAttrs hostNames (
    name:
    call ./host.nix {
      inherit name system;
      inherit (machines.${name}) kind rel sealed;
      export = exports.${name};
      steps = lib.attrValues (mkSteps (systemOf name) hostInstallers.${name});
      config = nixosConfigurations.${name}.config;
      freshLoader = freshConfigs.${name}.fleet.boot.loader;
      hasInstallFacts = hasHostFile name "install.json";
      hostKey = hostKeyOf name;
    }
  );

  # The SSH host key to expect of a machine reached with plain OpenSSH: the recorded one. Over
  # the tailnet Tailscale answers, and WireGuard has already proved which machine it is.
  hostKeyOf =
    name:
    if
      hasHostFile name "identity.json"
      && !nixosConfigurations.${name}.config.fleet.access.tailscale.enable
    then
      (identityOf name).ssh
    else
      "";

  # What `fleet deploy` and `fleet status` choose from (select.nix).
  selectHosts = import ./select.nix {
    inherit lib;
    table = map (
      name:
      let
        f = nixosConfigurations.${name}.config.fleet;
      in
      {
        inherit name;
        inherit (f) tags;
        user = f.deployUser;
        state =
          if machines.${name}.kind == "local" then
            "no:it is a local machine: once installed it is on its own"
          else if !isReady name then
            "no:it is not installed yet"
          else if !f.access.remote then
            "no:it has no remote access path (it is operated in person)"
          else if f.sealed then
            "sealed"
          else
            "open";
      }
    ) hostNames;
  };
  deploy = call ./deploy.nix { inherit system selectHosts canBuild; };
  status = call ./status.nix {
    inherit system selectHosts;
    addresses = lib.concatMapStringsSep " " (
      n:
      let
        a = nixosConfigurations.${n}.config.fleet.access.address;
      in
      lib.optionalString (a != null) "[${n}]=ssh:${a}"
    ) hostNames;
    hostKeys = lib.concatMapStringsSep " " (n: "[${n}]=${lib.escapeShellArg (hostKeyOf n)}") hostNames;
  };

  # `fleet image --any`: one image for however many machines. Each shows up on the tailnet, waiting,
  # under a name of its own (`fleet machines` lists them), and `fleet install <host> --via
  # tailscale:<that name>` makes it that machine of the fleet, as the same tailnet device.
  imageAny = lib.genAttrs [ "x86_64-linux" "aarch64-linux" ] (
    target:
    writeShellApplication {
      name = "fleet-image-any";
      runtimeInputs = lib.attrValues stepsFor.${target} ++ [ pkgs.coreutils ];
      text = ''
        [ $# -eq 2 ] && [ "$1" = --out ] || { echo "usage: fleet image --any [--system <architecture>] --out <file>" >&2; exit 2; }
        out=$2 flake=''${FLEET_FLAKE:-$PWD}
        rt=$(mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/fleet.XXXXXX")
        trap 'rm -rf "$rt"' EXIT
        fleet-session "$rt" "$flake" _any 1 1 0 ""
        ${lib.optionalString site.access.tailscale.enable ''
          fleet-authkey "$rt" "$flake" _any ${toString (7 * 86400)} true \
            ${lib.escapeShellArg (lib.concatStringsSep "," site.access.tailscale.tags)} ${lib.escapeShellArg (toString site.access.tailscale.clientId)}
        ''}
        echo "==> Writing an image for any machine" >&2
        fleet-image-identity "$rt" "$flake" "" ${lib.escapeShellArg (builtins.toJSON site.wifi)} "$out"
        echo "    wrote $out. Whoever has it can put a machine on your tailnet: keep it safe, delete it after use." >&2
        echo "    1. start any number of machines from it (sudo dd if=$out of=/dev/sdX bs=4M conv=fsync status=progress)" >&2
        echo "    2. fleet machines                                        which are waiting, and what they are" >&2
        echo "    3. fleet install <host> --via tailscale:maintenance-...   makes one that machine of your fleet" >&2
      '';
    }
  );
  # `fleet factory`: what an image can be made of, and what each machine's is made of.
  factoryList =
    let
      line =
        name: i:
        "${name}|${i.schematic.id}|${i.schematic.system}|${
          lib.concatStringsSep " " (i.schematic.extensions ++ i.schematic.kernelParams)
        }";
    in
    writeShellApplication {
      name = "fleet-factory";
      runtimeInputs = [
        pkgs.util-linux
        pkgs.coreutils
      ];
      text = ''
        echo "Extensions (fleet set installer.extensions; your own: extensions/<name>.nix):"
        echo
        fold -s -w 96 <<'EOF' | sed 's/^/  /'
        ${lib.concatStringsSep "\n" (lib.mapAttrsToList (n: d: "${n}: ${d}") factory.extensions)}
        EOF
        echo
        echo "Images (the same schematic is the same image, built once):"
        echo
        column -t -s '|' -o '   ' <<'EOF' | sed 's/^/  /'
        machine|schematic|architecture|extensions and kernel parameters
        ${lib.concatStringsSep "\n" (
          [ (line "(--any)" installers.${system}) ] ++ lib.mapAttrsToList line hostInstallers
        )}
        EOF
      '';
    };
  machinesWaiting = call ./machines.nix { };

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
      pkgs.gnugrep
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

      # Decrypted once for all of them: a hardware key may ask for a touch each time.
      seedValue=$(sops decrypt --extract '["seed"]' "$seed")
      fallbacks=()
      while read -r host idgen tcgen region fallback rel; do
        id=$rt/$host; mkdir -p "$id"
        printf '%s' "$seedValue" | fleet-derive "$host" "$idgen" "$tcgen" "$region" "$id"
        pub=$id/ssh_host_ed25519_key.pub
        mkdir -p "$flake/$rel"
        jq -n --arg ssh "$(cut -d' ' -f1-2 "$pub")" --arg age "$(ssh-to-age < "$pub")" \
          --arg tailcat "$(cat "$id/tailcat/client.pub")" '{ssh: $ssh, age: $age, tailcatClient: $tailcat}' > "$id/identity.json"
        if ! cmp -s "$id/identity.json" "$flake/$rel/identity.json"; then
          cp "$id/identity.json" "$flake/$rel/identity.json"; track "$flake/$rel/identity.json"
          echo "    ✓ recorded $rel/identity.json" >&2
        fi
        if [ "$fallback" = 1 ]; then fallbacks+=("$host"); fi
      done <<'EOF'
      ${lib.concatStringsSep "\n" syncHosts}
      EOF

      unset seedValue

      # Who decrypts what, now that every identity is recorded (Nix declares it).
      nix eval --raw "$flake#legacyPackages.${system}.fleet.sopsConfig" > "$rt/sops.yaml"
      export SOPS_CONFIG=$rt/sops.yaml

      # A break-glass key goes into the machine's own secrets, which no other machine can
      # decrypt, and out of the common ones, where it used to be. Written only if it changed.
      for host in "''${fallbacks[@]}"; do
        own=$flake/secrets/hosts/$host.yaml k="[\"tailcat-key-$host\"]"
        key=$(jq -c . "$rt/$host/tailcat/server.private.json")
        if [ ! -f "$own" ]; then
          mkdir -p "$flake/secrets/hosts"
          jq -n --arg n "tailcat-key-$host" --arg v "$key" '{($n): $v}' \
            | sops encrypt --filename-override "$own" --input-type json --output-type yaml /dev/stdin > "$own.new"
          mv "$own.new" "$own"; track "$own"
          echo "    ✓ stored $host's break-glass key (secrets/hosts/$host.yaml)" >&2
        elif [ "$(sops decrypt --extract "$k" "$own" 2>/dev/null)" != "$key" ]; then
          printf '%s' "$key" | jq -Rs . | sops set --value-stdin "$own" "$k"
          echo "    ✓ stored $host's break-glass key (secrets/hosts/$host.yaml)" >&2
        fi
        if [ -f "$common" ] && grep -q "^tailcat-key-$host:" "$common"; then sops unset "$common" "$k"; fi
      done

      for f in "$seed" "$flake/secrets/admin.yaml" "$common" "$flake"/secrets/hosts/*.yaml; do
        [ -f "$f" ] || continue
        # Of a machine that is no longer in the fleet: no rule says who may decrypt it.
        case $f in
          "$flake"/secrets/hosts/*)
            grep -qF "secrets/hosts/$(basename "$f" .yaml)\.yaml" "$rt/sops.yaml" ||
              { echo "    ! ''${f#"$flake"/} is of no machine in this fleet: delete it" >&2; continue; } ;;
        esac
        if ! out=$(sops updatekeys --yes "$f" 2>&1); then echo "$out" >&2; exit 1; fi
        case "$out" in *"synced with new keys"*) echo "    ✓ re-encrypted ''${f#"$flake"/}" >&2 ;; esac
      done
    '';
  };

  # canBuild HOST...: a machine of another architecture needs something that can build for it. Say
  # so before Nix does, with what to do about it.
  canBuild = ''
    canBuild() {
      local h want file systems=" ${lib.concatMapStringsSep " " (n: "${n}=${systemOf n}") hostNames} "
      for h; do
        case "$systems" in
          *" $h=x86_64-linux "*) want=x86_64-linux ;;
          *" $h=aarch64-linux "*) want=aarch64-linux ;;
          *) continue ;;
        esac
        [ "$want" != ${system} ] || continue
        if nix config show extra-platforms 2>/dev/null | tr ' ' '\n' | grep -qx "$want"; then continue; fi
        file=$(nix config show builders 2>/dev/null)
        case $file in @*) file=$(cat "''${file#@}" 2>/dev/null || true) ;; esac
        case $file in *"$want"*) continue ;; esac
        echo "fleet: $h is $want, and this computer (${system}) cannot build for it. Any of these will do:" >&2
        echo "  NixOS here:        boot.binfmt.emulatedSystems = [ \"$want\" ];  (most of it is downloaded, not built)" >&2
        echo "  another Linux:     install qemu-user-static, and extra-platforms = $want in /etc/nix/nix.conf" >&2
        echo "  a remote builder:  nix.buildMachines (or run fleet on a computer that is $want)" >&2
        return 1
      done
    }
  '';

  dispatcher = writeShellApplication {
    name = "fleet";
    runtimeInputs = [
      pkgs.nix
      pkgs.coreutils
      pkgs.gnugrep
    ];
    text = ''
      usage() {
        cat >&2 <<'EOF'
      usage: fleet install   <host> [--via <route>] [--wait <seconds>] [--yes]
             fleet adopt     <host> [--via <route>] [--wait <seconds>] [--yes]
             fleet deploy    [<host>|@<tag>...] [--canary <host>] [--parallel <n>] [--dry-run]  (all, if none named)
             fleet status    [<host>|@<tag>...] [--json]  what each machine runs, and whether it answers
             fleet hardware  <host> [--via <route>]   record its hardware again
             fleet fetch     <host> [--via <route>]   copy its own files (/etc/nixos) into the repo
             fleet export    <host> --out <dir>       its /etc/nixos, as install and deploy send it
             fleet image     <host> [--format disk|pxe] --out <file>  an image that installs this machine
             fleet image     --any [--system <architecture>] --out <file>  one for any machine: it then waits in
             fleet machines                           the list of machines that wait to be installed
             fleet factory                            what images can be made of, and what each machine's is
             fleet dashboard <host> [--via <route>]   what a machine in maintenance mode shows on its screen
             fleet connect   <host> [--via <route>] [--user <name>]
             fleet address   <host>
             fleet rejoin    <host> [--via <route>]   put it back on the tailnet, with a new key
             fleet bootstrap <host>
             fleet sync      (install, adopt and image run it; see the docs for when else)
             fleet [<journey>] [name=value]  guided (docs/reference/fleet-guided.md)
      routes: tailscale:<name>  ssh:[user@]<address>[:port]  tailcat:<address>
      option: --flake <dir> (default: the current directory)
      EOF
        exit "''${1:-2}"
      }
      args=()
      while [ $# -gt 0 ]; do
        case "$1" in
          --flake) [ $# -ge 2 ] || usage; FLEET_FLAKE=$(cd "$2" && pwd); shift ;;
          -h | --help) usage 0 ;;
          *) args+=("$1") ;;
        esac
        shift
      done
      set -- "''${args[@]}"
      export FLEET_FLAKE=''${FLEET_FLAKE:-$PWD}
      # Your age key, where sops looks for it: SOPS_AGE_KEY_FILE, or sops's own default file.
      # Only for what decrypts something: status and deploying sealed machines do not (CI).
      needKey() {
        [ -z "''${SOPS_AGE_KEY_FILE:-}''${SOPS_AGE_KEY:-}''${SOPS_AGE_KEY_CMD:-}" ] || return 0
        [ ! -f "''${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/keys.txt" ] || return 0
        echo "fleet: no age key: set SOPS_AGE_KEY_FILE to your age key file (sops's standard variable)" >&2
        exit 1
      }
      ${canBuild}
      at="$FLEET_FLAKE#legacyPackages.${system}.fleet"
      case "''${1:-}" in
        sync) shift; needKey; exec nix run "$at.sync" -- "$@" ;;
        deploy | status) cmd=$1; shift; exec nix run "$at.$cmd" -- "$@" ;;
        factory) shift; exec nix run "$at.factory" -- "$@" ;;
        machines) shift; needKey; exec nix run "$at.machines" -- "$@" ;;
        image)
          [ $# -ge 2 ] || usage
          needKey
          if [ "$2" = --any ]; then
            shift 2; target=${system}
            if [ "''${1:-}" = --system ]; then [ $# -ge 2 ] || usage; target=$2; shift 2; fi
            nix run "$at.sync"
            exec nix run "$at.imageAny.\"$target\"" -- "$@"
          fi
          host=$2; shift 2
          canBuild "$host"
          nix run "$at.sync"
          exec nix run "$at.hosts.\"$host\".image" -- "$@" ;;
        export)
          [ $# -ge 2 ] || usage
          host=$2; shift 2
          exec nix run "$at.hosts.\"$host\".export" -- "$@" ;;
        hardware | fetch | install | adopt | dashboard | connect | address | bootstrap | rejoin)
          [ $# -ge 2 ] || usage
          cmd=$1 host=$2; shift 2
          needKey
          case "$cmd" in install | adopt) canBuild "$host" ;; esac
          # Sync first: the machine must be able to decrypt its secrets, which are in its system.
          case "$cmd" in install | adopt) nix run "$at.sync" ;; esac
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
    imageAny
    deploy
    status
    dispatcher
    steps
    stepsFor
    ;
  machines = machinesWaiting;
  factory = factoryList;
}
