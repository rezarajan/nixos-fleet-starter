# fleet-config: read and change the fleet's settings, for the guided `fleet` (journeys.txt).
# The settings are data: site.json (fleet-wide, people, Wi-Fi) and hosts.json (the machines).
# Run in the fleet repo. Which settings exist, and their valid values: $FLEET_SETTINGS, made
# from modules/options.nix (lib/guide.nix).
#
#   targets | settings T | values T S      the lists the journeys offer
#   apply T S ACTION                        change a setting: "set V", "unset", "add V", "remove V"
#   names machines|users|networks|admins    one name per line
#   add-host, remove-host, add-user, remove-user, add-wifi, remove-wifi, secrets
#
# T is a target: "fleet-wide", "machine NAME", "user NAME" or "wifi NAME"; S starts with the
# setting's name.

SITE=site.json HOSTS=hosts.json
NODEFAULT=timeZone # settings without a default, which cannot be unset
die() { echo "fleet-config: $*" >&2; exit 1; }
[ -f "$SITE" ] && [ -f "$HOSTS" ] || die "run this in a fleet repo (site.json and hosts.json)"

# write FILE FILTER [jq options]: change a JSON file in place.
write() {
  local f=$1 filter=$2
  shift 2
  jq "$@" "$filter" "$f" >"$f.new" && mv "$f.new" "$f"
}
# A machine's entry, without the empty objects an unset leaves behind.
PRUNE='def prune: if type == "object" then with_entries(.value |= prune | select(.value != {})) else . end;'

# In a pipeline, grep reads all of its input (`>/dev/null`, not -q): with pipefail, -q quitting
# early makes the writer fail, and a valid value is refused.
rows() { awk -F'|' '!/^#/ && NF >= 5 { for (i = 1; i <= NF; i++) gsub(/^ +| +$/, "", $i); print $1 "|" $2 "|" $3 "|" $4 "|" $5 }' "$FLEET_SETTINGS"; }

# gen @LIST: the valid values of a setting, one per line (the value first).
gen() {
  case $1 in
    @zones) awk '!/^#/ {print $3}' "$FLEET_ZONES/zone1970.tab" | sort ;;
    @locales) find "$FLEET_LOCALES" -maxdepth 1 -printf '%f\n' | grep -E '^[a-z]{2,3}_[A-Z]{2}$' | sed 's/$/.UTF-8/' ;;
    @layouts) awk '/^! layout/ {on = 1; next} /^!/ {on = 0} on && NF {sub(/^ +/, ""); print}' "$FLEET_XKB" ;;
    @regions) tailcat genkey --region=list 2>&1 ;; # it lists on stderr
    @admins) jq -r '.users | to_entries[] | select(.value.admin // false) | .key' "$SITE" ;;
    @plugins) tr ' ' '\n' <<<"$FLEET_AGE_PLUGINS" ;;
    *) ;;
  esac
}

# names KIND
names() {
  case $1 in
    machines)
      { jq -r 'keys[]' "$HOSTS"; for d in hosts/*/default.nix; do [ ! -e "$d" ] || basename "$(dirname "$d")"; done; } | sort -u ;;
    users) jq -r '.users | keys[]' "$SITE" ;;
    networks) jq -r '(.wifi // {}) | keys[]' "$SITE" ;;
    admins) gen @admins ;;
    *) die "no names for '$1'" ;;
  esac
}

# resolve TARGET: file, base (the JSON path of the target's object) and rs (its scope).
resolve() {
  local t=$1
  read -r scope name <<<"$t"
  name=${name:-}
  case $scope in
    fleet-wide) rs=site file=$SITE base='[]' ;;
    machine) rs=machine file=$HOSTS base=$(jq -nc --arg n "$name" '[$n]')
      jq -e --arg n "$name" 'has($n)' "$HOSTS" >/dev/null || die "no machine '$name' in $HOSTS" ;;
    user) rs=user file=$SITE base=$(jq -nc --arg n "$name" '["users", $n]')
      jq -e --arg n "$name" '.users | has($n)' "$SITE" >/dev/null || die "no user '$name'" ;;
    wifi) rs=wifi file=$SITE base=$(jq -nc --arg n "$name" '["wifi", $n]')
      jq -e --arg n "$name" '(.wifi // {}) | has($n)' "$SITE" >/dev/null || die "no Wi-Fi network '$name'" ;;
    *) die "unknown target '$t'" ;;
  esac
}

# find_row SETTING: kind, allowed and desc of a setting in this target's scope.
find_row() {
  local sc st
  while IFS='|' read -r sc st kind allowed desc; do
    case ",$sc," in
      *",$rs,"*) if [ "$st" = "$1" ]; then return 0; fi ;;
      *) ;;
    esac
  done < <(rows)
  die "'$1' is not a setting of this target"
}

current() { jq -c --argjson b "$base" --arg p "$1" 'getpath($b + ($p | split("."))) | if . == null then empty else . end' "$file"; }

sshkey() { # a key, or the path of a .pub file
  local k=${1/#\~/$HOME}
  [ ! -f "$k" ] || k=$(head -n1 "$k")
  k=$(sed 's/^ *//; s/ *$//' <<<"$k")
  case $k in
    ssh-* | ecdsa-* | sk-*) printf '%s' "$k" ;;
    *) die "'$1' is not an SSH public key (ssh-ed25519 AAAA..., or the path of a .pub file)" ;;
  esac
}
keychoices() { # for a question: the keys found on this machine, or type one
  local f
  for f in "$HOME"/.ssh/*.pub; do [ ! -e "$f" ] || echo "add $f"; done
  echo "add…"
  echo "none"
}

drop_secret() { # forget a secret that nothing needs any more
  [ -f secrets/common.yaml ] || return 0
  sops unset secrets/common.yaml "[\"$1\"]" 2>/dev/null || true
}

cmd=${1:-}
[ $# -eq 0 ] || shift
case $cmd in
  targets)
    echo "fleet-wide    every machine: time zone, access, who may decrypt"
    names machines | sed 's/^/machine /'
    names users | sed 's/^/user    /'
    names networks | sed 's/^/wifi    /'
    ;;

  settings)
    resolve "$1"
    while IFS='|' read -r sc st kind allowed desc; do
      case ",$sc," in *",$rs,"*) ;; *) continue ;; esac
      c=$(current "$st")
      c=${c:-default}
      printf '%-32s %-18s %s\n' "$st" "[${c:0:16}]" "$desc"
    done < <(rows)
    ;;

  values)
    resolve "$1"
    st=${2%% *}
    find_row "$st"
    case $kind in
      bool) echo "set true"; echo "set false" ;;
      enum) for v in $allowed; do echo "set $v"; done ;;
      int | text)
        if [ -n "$allowed" ]; then gen "$allowed" | sed 's/^/set /'; else echo "set…"; fi ;;
      list)
        case $allowed in
          @sshkeys) keychoices | grep -v '^none$' ;;
          @*) gen "$allowed" | sed 's/^/add /' ;;
          *) echo "add…" ;;
        esac
        jq -r --argjson b "$base" --arg p "$st" 'getpath($b + ($p | split("."))) // [] | .[]' "$file" | sed 's/^/remove /' ;;
      *) die "bad kind '$kind'" ;;
    esac
    case $kind in list) ;; *)
      [ "$st" = "$NODEFAULT" ] || echo "unset" ;;
    esac
    ;;

  apply)
    resolve "$1"
    st=${2%% *}
    find_row "$st"
    read -r verb rest <<<"$3"
    rest=${rest:-}
    case $verb in
      set | add | remove) [ -n "$rest" ] || die "$verb needs a value" ;;
      unset | none) [ "$st" != "$NODEFAULT" ] || die "$st has no default: set it instead" ;;
      *) die "unknown action '$3'" ;;
    esac
    v=$rest # the whole text, except where a line carries a description after the value
    case $kind in
      bool | int | enum) v=${rest%% *} ;;
      *) case $allowed in "" | @sshkeys) ;; *) v=${rest%% *} ;; esac ;;
    esac
    if [ "$verb" = set ] || [ "$verb" = add ]; then
      case $kind in
        bool) case $v in true | false) ;; *) die "'$v' is not true or false" ;; esac ;;
        int) [[ $v =~ ^[0-9]+$ ]] || die "'$v' is not a whole number" ;;
        enum) grep -qxF -- "$v" < <(tr ' ' '\n' <<<"$allowed") || die "'$v' is not one of: $allowed" ;;
        *) ;;
      esac
      case $allowed in
        @sshkeys) v=$(sshkey "$rest") ;;
        @*) gen "$allowed" | awk '{print $1}' | grep -xF -- "$v" >/dev/null || die "'$v' is not a valid value for $st" ;;
        *) ;;
      esac
      case $st in
        secrets.admins) [[ $v =~ ^age1[a-z0-9]+$ ]] || die "'$v' is not an age recipient (age1...)" ;;
        access.tailcat.allowedClients) case $v in nodekey:*) ;; *) die "'$v' is not a Tailcat client key (nodekey:...)" ;; esac ;;
        *) ;;
      esac
    fi
    if [ "$verb" = set ] && [ "$rs:$st:$v" = user:admin:false ] && [ "$name" = "$(jq -r .deployUser "$SITE")" ]; then
      die "$name is the deployUser: it must stay an administrator"
    fi
    case $verb:$kind in
      set:bool | set:int) json=$v ;;
      set:* | add:* | remove:*) json=$(jq -Rn --arg v "$v" '$v') ;;
      *) json=null ;;
    esac
    case $verb in
      set) f='setpath($P; $x)' ;;
      unset | none) f='delpaths([$P])' ;;
      add) f='(getpath($P) // []) as $l | if any($l[]; . == $x) then . else setpath($P; $l + [$x]) end' ;;
      *) f='setpath($P; (getpath($P) // []) - [$x])' ;;
    esac
    f='($b + ($p | split("."))) as $P | '$f
    [ "$rs" != machine ] || f="$f | .[\$n] |= prune"
    write "$file" "$PRUNE $f" --argjson b "$base" --arg p "$st" --argjson x "$json" --arg n "$name"
    echo "fleet-config: ${rs/site/fleet-wide} ${name:+$name }$st: $3" >&2
    ;;

  add-host) # NAME ENCRYPT(yes|no)
    n=$1
    [[ $n =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || die "'$n' is not a host name (a-z, 0-9 and -)"
    names machines | grep -xF -- "$n" >/dev/null && die "'$n' is already a machine"
    write "$HOSTS" '.[$n] = (if $enc == "yes" then {} else {disk: {encrypt: false}} end)' --arg n "$n" --arg enc "${2:-yes}"
    ;;

  remove-host) # NAME
    n=$1
    names machines | grep -xF -- "$n" >/dev/null || die "no machine '$n'"
    write "$HOSTS" 'del(.[$n])' --arg n "$n"
    rm -rf "hosts/$n"
    drop_secret "tailcat-key-$n"
    ;;

  add-user) # NAME ADMIN(yes|no) PASSWORD(default|yes|no) KEY("add K"|none)
    n=$1
    [[ $n =~ ^[a-z_][a-z0-9_-]*$ ]] || die "'$n' is not a user name (a-z, 0-9, - and _)"
    if names users | grep -xF -- "$n" >/dev/null; then echo "fleet-config: $n already exists, left as it is" >&2; exit 0; fi
    key=""
    case ${4:-none} in add\ *) key=$(sshkey "${4#add }") ;; *) ;; esac
    write "$SITE" '.users[$n] = ({}
        + (if $admin == "yes" then {admin: true} else {} end)
        + (if $pw == "yes" then {password: true} elif $pw == "no" then {password: false} else {} end)
        + (if $key != "" then {sshKeys: [$key]} else {} end))' \
      --arg n "$n" --arg admin "${2:-no}" --arg pw "${3:-default}" --arg key "$key"
    ;;

  wants-password) # USER: does this user log in with a password?
    jq -e --arg n "$1" '.users[$n] | if has("password") then .password else (.admin // false | not) end' "$SITE" >/dev/null
    ;;

  remove-user) # NAME
    n=$1
    names users | grep -xF -- "$n" >/dev/null || die "no user '$n'"
    [ "$n" != "$(jq -r .deployUser "$SITE")" ] || die "$n is the deployUser: choose another admin first (fleet set)"
    write "$SITE" 'del(.users[$n])' --arg n "$n"
    drop_secret "password-hash-$n"
    ;;

  add-wifi) # NETWORK SSID HIDDEN(yes|no)
    n=$1
    [[ $n =~ ^[a-z0-9-]+$ ]] || die "'$n' is not a network name (a-z, 0-9 and -)"
    names networks | grep -xF -- "$n" >/dev/null && die "network '$n' exists: change it with fleet set"
    write "$SITE" '.wifi[$n] = ({ssid: $ssid} + (if $hidden == "yes" then {hidden: true} else {} end))' \
      --arg n "$n" --arg ssid "$2" --arg hidden "${3:-no}"
    ;;

  remove-wifi) # NETWORK
    n=$1
    names networks | grep -xF -- "$n" >/dev/null || die "no network '$n'"
    write "$SITE" 'del(.wifi[$n])' --arg n "$n"
    drop_secret "wifi-$n"
    ;;

  secrets) # the secrets this fleet needs, and whether each is stored
    # Fleet-wide, and each machine (its entry over site.json): a machine's own users or Wi-Fi
    # need their secrets too. The `secrets` check holds this to what the machines declare.
    jq -rn --slurpfile s "$SITE" --slurpfile h "$HOSTS" '$s[0] as $s | [$s] + [$h[0][] | $s * .] | map(
        (if .access.tailscale.enable // true then "tailscale-auth-key" else empty end),
        (.users // {} | to_entries[] | select(.value | if has("password") then .password else (.admin // false | not) end) | "password-hash-" + .key),
        (.wifi // {} | keys[] | "wifi-" + .)) | unique[]' | while read -r k; do
      if [ -f secrets/common.yaml ] && sops decrypt --extract "[\"$k\"]" secrets/common.yaml >/dev/null 2>&1; then s=stored; else s=MISSING; fi
      printf '%-34s [%s]\n' "$k" "$s"
    done
    ;;

  keychoices) keychoices ;;
  names) names "$1" ;;
  *) die "unknown command '$cmd'" ;;
esac
