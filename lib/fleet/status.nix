# fleet status: each machine as it is now, asked over its own access path (direct.nix), next to
# what the repo builds for it. Changes nothing, and needs no age key.
#
#   current    it runs the very system the repo builds for it (sealed machines)
#   outdated   it does not: deploy it
#   open       it answers; its owner's changes are part of its system, so there is none to compare
#   online     it answers, and there was nothing to compare with (--fast)
#   offline    no answer
{
  writeShellApplication,
  coreutils,
  jq,
  util-linux,
  nix,
  system,
  selectHosts,
  hostKeys,
  addresses,
  fleet-direct,
}:
writeShellApplication {
  name = "fleet-status";
  runtimeInputs = [
    coreutils
    jq
    util-linux
    nix
    fleet-direct
  ];
  text = ''
    usage() {
      cat >&2 <<'EOF'
    usage: fleet status [<machine>|@<tag>|@sealed|@open|@all ...] [options]   (none named: @all)
      --json             for other programs: a list of machines
      --fast             do not evaluate the fleet: no current or outdated, only what answers
      --wait <seconds>   how long a machine may take to answer (default 15)
    EOF
      exit 2
    }
    ${selectHosts}
    names=() json=no fast=no wait=15
    while [ $# -gt 0 ]; do
      case $1 in
        --json) json=yes ;;
        --fast) fast=yes ;;
        --wait) [[ ''${2:-} =~ ^[0-9]+$ ]] || usage; wait=$2; shift ;;
        -*) echo "fleet: unknown option $1" >&2; usage ;;
        *) names+=("$1") ;;
      esac
      shift
    done
    select_hosts "''${names[@]}"
    if [ "''${#picked[@]}" -eq 0 ]; then
      if [ "$json" = yes ]; then echo "[]"; else echo "fleet: no installed machine is reachable remotely yet" >&2; fi
      exit 0
    fi
    rt=$(mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/fleet-status.XXXXXX")
    trap 'rm -rf "$rt"' EXIT
    declare -A hostkey=(${hostKeys}) route=(${addresses})

    # What the repo builds for the sealed ones: evaluated while the machines answer, ten at a time.
    want() {
      local i list sealed=()
      for h in "''${picked[@]}"; do row "$h"; if [ "$state" = sealed ]; then sealed+=("$h"); fi; done
      for ((i = 0; i < ''${#sealed[@]}; i += 10)); do
        list=$(printf '"%s" ' "''${sealed[@]:i:10}")
        nix eval --json "''${FLEET_FLAKE:-$PWD}#legacyPackages.${system}.fleet.systems" --apply "s: { inherit (s) $list; }"
      done | jq -s 'add // {}' >"$rt/want.json"
    }
    # ask HOST USER: its answer, in $rt/HOST/answer once it is complete.
    ask() {
      fleet-direct "$rt/$1" "$1" "''${hostkey[$1]:-}" "''${route[$1]:-}"
      if timeout "$wait" "$rt/$1/conn/bin/ssh" -l "$2" fleet-target 'sh -s' >"$rt/$1/partial" 2>/dev/null <<'EOF'
    readlink -f /run/current-system
    cat /run/current-system/nixos-version; echo
    if [ "$(readlink -f /run/booted-system/kernel)" = "$(readlink -f /run/current-system/kernel)" ]; then echo false; else echo true; fi
    systemctl list-units --state=failed --plain --no-legend | cut -d' ' -f1 | tr '\n' ' '; echo
    cut -d. -f1 /proc/uptime
    df --output=pcent / | tail -n 1 | tr -dc 0-9; echo
    EOF
      then mv "$rt/$1/partial" "$rt/$1/answer"; fi
    }
    echo '{}' >"$rt/want.json"
    if [ "$fast" = no ]; then want & evaluation=$!; fi
    asked=()
    for h in "''${picked[@]}"; do
      row "$h"
      mkdir -p "$rt/$h"
      ask "$h" "$user" & asked+=($!)
      # Not a whole large fleet at once: 32 connections.
      if [ $((''${#asked[@]} % 32)) -eq 0 ]; then wait "''${asked[@]}"; fi
    done
    wait "''${asked[@]}"
    if [ "$fast" = no ] && ! wait "$evaluation"; then
      echo "fleet: the fleet does not evaluate (nix flake check), so there is nothing to compare with" >&2
      echo '{}' >"$rt/want.json"
    fi

    for h in "''${picked[@]}"; do
      row "$h"
      v=("" "" "" "" "" "")
      if [ -e "$rt/$h/answer" ]; then mapfile -t v <"$rt/$h/answer"; fi
      jq -n --slurpfile want "$rt/want.json" --arg name "$h" --arg kind "$state" --arg tags "$tags" \
        --arg system "''${v[0]}" --arg nixos "''${v[1]}" --arg reboot "''${v[2]}" --arg failed "''${v[3]}" \
        --arg uptime "''${v[4]}" --arg disk "''${v[5]}" '
        ($want[0][$name]) as $w
        | {name: $name, kind: $kind, tags: ($tags | split(",") | map(select(. != ""))), online: ($system != "")}
        | if .online | not then . + {state: "offline"} else . + {
            state: (if $kind == "open" then "open" elif $w == null then "online" elif $w == $system then "current" else "outdated" end),
            system: $system, wanted: $w, nixos: $nixos, needsReboot: ($reboot == "true"),
            failedUnits: ($failed | split(" ") | map(select(. != ""))),
            uptimeSeconds: ($uptime | tonumber? // null), diskUsedPercent: ($disk | tonumber? // null)
          } end'
    done | jq -s . >"$rt/status.json"
    if [ "$json" = yes ]; then cat "$rt/status.json"; exit 0; fi
    {
      printf 'MACHINE\tSTATE\tNIXOS\tUP\tDISK\tNOTES\n'
      jq -r '.[] | [.name, .state, (.nixos // "-"),
        (if .uptimeSeconds then (.uptimeSeconds / 86400 | floor | tostring) + "d" else "-" end),
        (if .diskUsedPercent then (.diskUsedPercent | tostring) + "%" else "-" end),
        ([(if .needsReboot then "reboot for its new kernel" else empty end),
          (if (.failedUnits // []) != [] then "failed: " + (.failedUnits | join(" ")) else empty end)] | join("; ") | if . == "" then "-" else . end)]
        | @tsv' "$rt/status.json"
    } | column -t -s "$(printf '\t')"
  '';
}
