# Every setting `fleet set` offers, with every value it offers, on every kind of target: each
# must apply and land in the JSON as offered, and every value added must also come off again.
# Some wrong values must be refused. Run by the `settings` check (flake.nix) in a copy of the
# template, with $FLEET_SETTINGS (the settings list) and an SSH key in ~/.ssh.
set -euo pipefail
fleet-config add-host pc yes open
fleet-config add-wifi office Office no
fleet-config apply "machine pc" tags "add server" # which makes the tag a target
# The settings files (site.json, each machine's host.json): saved, then put back after each change.
files=(site.json hosts/managed/*/host.json)
save() { for f in "${files[@]}"; do cp "$f" "$f.orig"; done; }
restore() { for f in "${files[@]}"; do cp "$f.orig" "$f"; done; }
same() { for f in "${files[@]}"; do cmp -s "$f" "$f.orig" || return 1; done; }
save
tested=0 failed=0
fail() { echo "FAIL: $*" >&2; failed=$((failed + 1)); }

# The setting's kind and allowed values in its row of the settings list, for scope $1.
row() { awk -F' *[|] *' -v sc="$1" -v st="$2" '!/^#/ && index("," $1 ",", "," sc ",") && $2 == st { print $3 "|" $4; exit }' "$FLEET_SETTINGS"; }
# What a "…" line is typed with.
typed() {
  case $1 in
    sshKeys) echo "ssh-ed25519 AAAAtyped typed" ;;
    secrets.admins) echo "age1typed" ;;
    access.tailcat.allowedClients) echo "nodekey:typed" ;;
    access.tailscale.tags) echo "tag:typed" ;;
    *) case $2 in int) echo 7 ;; *) echo typed ;; esac ;;
  esac
}
# check TARGET SETTING ACTION: apply it, then compare the JSON with what it should be.
check() {
  local t=$1 st=$2 action=$3 verb v file path scope kind allowed want got
  read -r verb v <<<"$action"
  v=${v:-}
  case $t in
    fleet-wide) file=site.json path='[]' scope=site ;;
    machine\ *) file=hosts/managed/${t#machine }/host.json path='[]' scope=machine ;;
    tag\ *) file=site.json path="[\"tagged\",\"${t#tag }\"]" scope=tag ;;
    user\ *) file=site.json path="[\"users\",\"${t#user }\"]" scope=user ;;
    wifi\ *) file=site.json path="[\"wifi\",\"${t#wifi }\"]" scope=wifi ;;
  esac
  IFS='|' read -r kind allowed < <(row "$scope" "$st")
  case $kind:$allowed in
    bool:* | int:* | enum:*) v=${v%% *} ;;
    *:@sshkeys) [ ! -f "$v" ] || v=$(cat "$v") ;;
    *:@*) v=${v%% *} ;;
    *) ;;
  esac
  case $kind in bool | int) want=$v ;; *) want=$(jq -nc --arg v "$v" '$v') ;; esac
  tested=$((tested + 1))
  if [ "$t:$st:$action" = "user admin:admin:set false" ]; then # the deployUser stays an admin
    ! fleet-config apply "$t" "$st" "$action" 2>/dev/null || fail "$t $st: $action was not refused"
    return
  fi
  fleet-config apply "$t" "$st" "$action" 2>/dev/null || { fail "$t $st: $action was refused"; return; }
  got=$(jq -c --argjson p "$path" --arg s "$st" 'getpath($p + ($s | split(".")))' "$file")
  case $verb in
    set) [ "$got" = "$want" ] || fail "$t $st: $action gave $got, not $want" ;;
    unset) [ "$got" = null ] || fail "$t $st: unset left $got" ;;
    add) jq -e --argjson w "$want" 'index($w) != null' <<<"$got" >/dev/null || fail "$t $st: $action gave $got"
      check "$t" "$st" "remove $v" ;;
    remove) jq -e --argjson w "$want" '. == null or index($w) == null' <<<"$got" >/dev/null || fail "$t $st: $action left $got" ;;
  esac
}

while read -r t; do
  while read -r st _; do
    while IFS= read -r line; do
      case $line in *…) IFS='|' read -r kind _ < <(row "$(case $t in fleet-wide) echo site ;; *) echo "${t%% *}" ;; esac)" "$st")
        line="${line%…} $(typed "$st" "$kind")" ;; esac
      case $line in remove\ *) continue ;; esac # each add is removed again above
      check "$t" "$st" "$line"
      restore
    done < <(fleet-config values "$t" "$st")
  done < <(fleet-config settings "$t")
done < <(fleet-config targets | awk '{ print ($1 == "fleet-wide") ? $1 : $1 " " $2 }')

# Wrong values are refused, and change nothing.
for bad in "fleet-wide|timeZone|set Mars/Base" "fleet-wide|access.tailcat.region|set 1" \
  "machine pc|disk.encrypt|set maybe" "machine pc|identity.generation|set two" \
  "machine pc|boot.loader|set lilo" "fleet-wide|secrets.admins|add ssh-rsa x" \
  "machine pc|tags|add not@tag" "tag nobodys|sealed|set true" "tag server|secrets.admins|add age1x" \
  "tag server|access.tailscale.tags|add server" "machine pc|access.address|set not an address" \
  "user admin|sshKeys|add not-a-key" "fleet-wide|timeZone|unset"; do
  IFS='|' read -r t st action <<<"$bad"
  tested=$((tested + 1))
  if fleet-config apply "$t" "$st" "$action" 2>/dev/null; then fail "$t $st: $action was accepted"; fi
  same || fail "$t $st: refused $action changed the files"
done

echo "settings: $tested values, $failed failed"
[ "$failed" -eq 0 ]
