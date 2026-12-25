# fleet deploy: a rollout, over as many machines as you name.
#
#   1. build     every machine's deploy program (host.nix), which holds a sealed machine's system.
#                One that does not build stops here, with no machine touched.
#   2. canary    with --canary: those first, on their own. Unless all of them come out well, stop.
#   3. the rest  up to --parallel at once. A machine that is off or fails does not stop the others.
#   4. summary   what became of each one
#
# Each machine undoes its own bad deploy (activate.nix): if this command cannot reach it again on
# a new connection, it goes back to the system it ran before.
{
  writeShellApplication,
  coreutils,
  gnugrep,
  gnused,
  nix,
  system,
  selectHosts,
  canBuild,
}:
writeShellApplication {
  name = "fleet-deploy";
  runtimeInputs = [
    coreutils
    gnugrep
    gnused
    nix
  ];
  text = ''
    usage() {
      cat >&2 <<'EOF'
    usage: fleet deploy [<machine>|@<tag>|@sealed|@open|@all ...] [options]   (none named: @all)
      --canary <machines>    deploy these first; stop unless they come out well
      --parallel <n>         how many at once (default 10)
      --dry-run              build everything, change nothing
      --wait <seconds>       how long a machine may take to answer (default 60)
      --rollback <seconds>   how long a machine waits to be reached again before it goes back to
                             its previous system (default 600; 0: never)
      --via <route>          how to reach it (one machine)
      --batch <n>            how many to evaluate at once (default 10; fewer needs less memory)
    EOF
      exit 2
    }
    number() { [[ $2 =~ ^[0-9]+$ ]] || { echo "fleet: $1 takes a number, not '$2'" >&2; exit 2; }; }
    ${selectHosts}
    ${canBuild}
    names=() canary="" parallel=10 batch=10 dry=no via="" pass=()
    while [ $# -gt 0 ]; do
      case $1 in
        --canary=* | --parallel=* | --wait=* | --rollback=* | --via=* | --batch=*) set -- "''${1%%=*}" "''${1#*=}" "''${@:2}" ;;
      esac
      case $1 in
        --canary | --parallel | --wait | --rollback | --via | --batch)
          [ $# -ge 2 ] || { echo "fleet: $1 needs a value" >&2; usage; } ;;
      esac
      case $1 in
        --canary) canary=$2; shift ;;
        --parallel) number "$1" "$2"; parallel=$2; shift ;;
        --batch) number "$1" "$2"; batch=$2; shift ;;
        --wait | --rollback) number "$1" "$2"; pass+=("$1" "$2"); shift ;;
        --via) via=$2; pass+=("$1" "$2"); shift ;;
        --dry-run) dry=yes ;;
        -*) echo "fleet: unknown option $1" >&2; usage ;;
        *) names+=("$1") ;;
      esac
      shift
    done
    if [ "$parallel" -eq 0 ] || [ "$batch" -eq 0 ]; then echo "fleet: --parallel and --batch are at least 1" >&2; exit 2; fi

    first=()
    if [ -n "$canary" ]; then select_hosts "$canary"; first=("''${picked[@]}"); fi
    select_hosts "''${names[@]}"
    all=("''${picked[@]}")
    [ "''${#all[@]}" -gt 0 ] || { echo "fleet: no machine to deploy: none is installed yet (or reachable remotely)" >&2; exit 1; }
    for h in "''${first[@]}"; do
      case " ''${all[*]} " in *" $h "*) ;; *) echo "fleet: the canary $h is not among the machines to deploy" >&2; exit 2 ;; esac
    done
    rest=()
    for h in "''${all[@]}"; do case " ''${first[*]} " in *" $h "*) ;; *) rest+=("$h") ;; esac; done
    if [ -n "$via" ] && [ "''${#all[@]}" -ne 1 ]; then echo "fleet: --via is a route to one machine: name it" >&2; exit 2; fi

    # An open machine is reached with keys derived from the fleet seed (session.nix).
    if [ -z "''${SOPS_AGE_KEY_FILE:-}''${SOPS_AGE_KEY:-}''${SOPS_AGE_KEY_CMD:-}" ] && [ ! -f "''${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/keys.txt" ]; then
      for h in "''${all[@]}"; do
        row "$h"
        if [ "$state" = open ]; then
          echo "fleet: $h is an open machine, which takes your age key: set SOPS_AGE_KEY_FILE, or deploy the sealed ones only: fleet deploy @sealed" >&2
          exit 1
        fi
      done
    fi

    # An open machine builds itself; a sealed one's system is built here.
    for h in "''${all[@]}"; do
      row "$h"
      if [ "$state" = sealed ]; then canBuild "$h" || exit 1; fi
    done

    flake=''${FLEET_FLAKE:-$PWD}
    at="$flake#legacyPackages.${system}.fleet"
    rt=$(mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/fleet-deploy.XXXXXX")
    trap 'rm -rf "$rt"' EXIT

    echo "==> Building for ''${#all[@]} machine(s): ''${all[*]}" >&2
    for ((i = 0; i < ''${#all[@]}; i += batch)); do
      refs=()
      for h in "''${all[@]:i:batch}"; do refs+=("$at.hosts.\"$h\".deploy"); done
      nix build --out-link "$rt/build$i" "''${refs[@]}" ||
        { echo "fleet: that did not build, so no machine was changed" >&2; exit 1; }
    done
    if [ "$dry" = yes ]; then echo "==> Built; nothing was deployed (--dry-run)" >&2; exit 0; fi

    # one HOST: run its program, and keep how it ended. Several at once: each line says whose it is.
    one() {
      local rc=0 program=("$rt"/build*/bin/fleet-deploy-"$1")
      if [ "''${#all[@]}" -eq 1 ]; then
        "''${program[0]}" "''${pass[@]}" || rc=$?
      else
        "''${program[0]}" "''${pass[@]}" 2>&1 </dev/null | sed -u "s/^/[$1] /" >&2 || rc=''${PIPESTATUS[0]}
      fi
      echo "$rc" >"$rt/$1.rc"
    }
    wave() {
      local h
      for h in "$@"; do
        while [ "$(jobs -rp | wc -l)" -ge "$parallel" ]; do wait -n || true; done
        if [ "''${#all[@]}" -eq 1 ]; then one "$h"; else one "$h" & fi
      done
      wait
    }
    # Exit status of a machine's program: 0 done, 4 done but some units failed, 75 no answer.
    summary() {
      local h rc ok=() off=() bad=() degraded=() untouched=()
      for h in "''${all[@]}"; do
        rc=$(cat "$rt/$h.rc" 2>/dev/null || echo none)
        case $rc in
          0) ok+=("$h") ;;
          4) degraded+=("$h") ;;
          75) off+=("$h") ;;
          none) untouched+=("$h") ;;
          *) bad+=("$h") ;;
        esac
      done
      echo "==> ''${#ok[@]} of ''${#all[@]} up to date" >&2
      [ "''${#degraded[@]}" -eq 0 ] || echo "    ! deployed, but some units failed: ''${degraded[*]}" >&2
      [ "''${#off[@]}" -eq 0 ] || echo "    - no answer (deploy again when they are on): ''${off[*]}" >&2
      [ "''${#bad[@]}" -eq 0 ] || echo "    ! failed: ''${bad[*]}" >&2
      [ "''${#untouched[@]}" -eq 0 ] || echo "    - not touched: ''${untouched[*]}" >&2
      # A machine that is off is no failure in a rollout to many; one you named is.
      [ $((''${#bad[@]} + ''${#degraded[@]} + ''${#untouched[@]})) -eq 0 ] || return 1
      for h in "''${off[@]}"; do case " ''${names[*]//,/ } " in *" $h "*) return 1 ;; esac; done
    }

    if [ "''${#first[@]}" -gt 0 ]; then
      echo "==> Canary: ''${first[*]}" >&2
      wave "''${first[@]}"
      for h in "''${first[@]}"; do
        if [ "$(cat "$rt/$h.rc")" != 0 ]; then
          echo "fleet: the canary $h did not come out well, so the rollout stops here" >&2
          summary || true
          exit 1
        fi
      done
    fi
    if [ "''${#rest[@]}" -gt 0 ]; then
      echo "==> Deploying: ''${rest[*]}" >&2
      wave "''${rest[@]}"
    fi
    summary
  '';
}
