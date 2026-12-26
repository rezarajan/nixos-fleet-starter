# fleet-config: read and change the fleet's settings, for the guided `fleet` (journeys.txt).
# The settings are data: site.json (fleet-wide, people, Wi-Fi), and each machine's host.json
# in hosts/managed/<name>/ or hosts/local/<name>/ (or its entry in hosts.json, the first layout).
# Run in the fleet repo. Which settings exist, and their valid values: $FLEET_SETTINGS, made
# from modules/options.nix (lib/guide.nix).
#
#   targets | settings T | values T S      the lists the journeys offer
#   apply T S ACTION                        change a setting: "set V", "unset", "add V", "remove V"
#   names machines|tags|users|networks|zones     one name per line
#   add-host, remove-host, add-user, remove-user, add-wifi, remove-wifi, secrets, encrypted
#   kinds                                   how a machine can be kept (for add)
#   migrate                                 hosts.json's machines into hosts/managed, sealed
#
# T is a target: "fleet-wide", "tag NAME" (every machine with it), "machine NAME", "user NAME" or
# "wifi NAME"; S starts with the
# setting's name.

SITE=site.json HOSTS=hosts.json # hosts.json: the first layout, read and changed where it is
NODEFAULT=timeZone # settings without a default, which cannot be unset
die() { echo "fleet-config: $*" >&2; exit 1; }
[ -f "$SITE" ] || die "run this in a fleet repo (site.json)"

# hostdir NAME: a machine's folder in the current layout (hosts/managed or hosts/local), if any.
hostdir() {
  local k
  for k in managed local; do
    if [ -f "hosts/$k/$1/host.json" ]; then
      echo "hosts/$k/$1"
      return 0
    fi
  done
  return 1
}
legacy() { [ -f "$HOSTS" ] && jq -e --arg n "$1" 'has($n)' "$HOSTS" >/dev/null; }
# The machines of the first layout: hosts.json's, and hosts/<name>/ with a default.nix.
legacy_names() {
  local f
  [ ! -f "$HOSTS" ] || jq -r 'keys[]' "$HOSTS"
  for f in hosts/*/default.nix; do [ ! -e "$f" ] || basename "$(dirname "$f")"; done
}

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
    @zones) { echo UTC; awk '!/^#/ {print $3}' "$FLEET_ZONES/zone1970.tab" | sort; } ;;
    @locales) find "$FLEET_LOCALES" -maxdepth 1 -printf '%f\n' | grep -E '^[a-z]{2,3}_[A-Z]{2}$' | sed 's/$/.UTF-8/' ;;
    @layouts) awk '/^! layout/ {on = 1; next} /^!/ {on = 0} on && NF {sub(/^ +/, ""); print}' "$FLEET_XKB" ;;
    @regions) tailcat genkey --region=list 2>&1 ;; # it lists on stderr
    @tags) names tags ;;
    @admins) jq -r '.users | to_entries[] | select(.value.admin // false) | .key' "$SITE" ;;
    @extensions) printf '%s\n' "wifi     on by itself when there are networks" "drivers  every driver and firmware file (large)" \
      "zfs      for a disk layout that uses it" "bcachefs for a disk layout that uses it"
      for e in extensions/*.nix; do [ ! -e "$e" ] || echo "$(basename "$e" .nix)  extensions/$(basename "$e")"; done ;;
    @plugins) tr ' ' '\n' <<<"$FLEET_AGE_PLUGINS" ;;
    *) ;;
  esac
}

# names KIND
names() {
  case $1 in
    machines)
      {
        legacy_names
        for d in hosts/managed/*/host.json hosts/local/*/host.json; do [ ! -e "$d" ] || basename "$(dirname "$d")"; done
      } | grep -vxE 'managed|local' | sort -u ;;
    users) jq -r '.users | keys[]' "$SITE" ;;
    # Those some machine has, and those with settings.
    tags)
      {
        jq -r '(.tagged // {}) | keys[]' "$SITE"
        [ ! -f "$HOSTS" ] || jq -r '.[].tags // [] | .[]' "$HOSTS"
        for d in hosts/managed/*/host.json hosts/local/*/host.json; do [ ! -e "$d" ] || jq -r '.tags // [] | .[]' "$d"; done
      } | sort -u ;;
    networks) jq -r '(.wifi // {}) | keys[]' "$SITE" ;;
    zones) gen @zones ;;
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
    tag) rs=tag file=$SITE base=$(jq -nc --arg n "$name" '["tagged", $n]')
      names tags | grep -xF -- "$name" >/dev/null ||
        die "no machine has the tag '$name': give it to one first (fleet set, machine <name>, tags)" ;;
    machine) rs=machine
      if d=$(hostdir "$name"); then
        file=$d/host.json base='[]'
      elif legacy "$name"; then
        file=$HOSTS base=$(jq -nc --arg n "$name" '[$n]')
      else
        die "no machine '$name'"
      fi ;;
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

# starting_files DIR [IMPORT]: a machine's configuration.nix and hardware-configuration.nix, as
# on any NixOS machine, where it has none yet. IMPORT: one more file configuration.nix imports.
starting_files() {
  local d=$1 extra=${2:-}
  if [ ! -f "$d/configuration.nix" ]; then
    {
      cat <<'EOF'
# This machine's own NixOS configuration: add to it as on any NixOS machine.
# The fleet's settings for it (people, Wi-Fi, how it is reached) are kept in the fleet repo.
{ ... }:
{
EOF
      if [ -n "$extra" ]; then
        printf '  imports = [\n    ./hardware-configuration.nix\n    %s\n  ];\n' "$extra"
      else
        echo '  imports = [ ./hardware-configuration.nix ];'
      fi
      echo '}'
    } >"$d/configuration.nix"
  fi
  if [ ! -f "$d/hardware-configuration.nix" ]; then
    cat >"$d/hardware-configuration.nix" <<'EOF'
# This machine's hardware: facter.json (from nixos-facter), recorded when it was installed.
# After a hardware change, record it again: `sudo fleet-hardware` on the machine, or
# `fleet hardware <name>` in the fleet repo. Add hardware settings of your own here.
{ lib, ... }:
{
  hardware.facter.reportPath = lib.mkIf (builtins.pathExists ./facter.json) ./facter.json;
}
EOF
  fi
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
    names tags | sed 's/^/tag     /'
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
          @tags) gen @tags | sed 's/^/add /'; echo "add…" ;;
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
      unset) [ "$st" != "$NODEFAULT" ] || die "$st has no default: set it instead" ;;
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
        @tags) [[ $v =~ ^[A-Za-z0-9_-]+$ ]] || die "'$v' is not a tag (letters, digits, - and _)" ;;
        @*) gen "$allowed" | awk '{print $1}' | grep -xF -- "$v" >/dev/null || die "'$v' is not a valid value for $st" ;;
        *) ;;
      esac
      case $st in
        secrets.admins) [[ $v =~ ^age1[a-z0-9]+$ ]] || die "'$v' is not an age recipient (age1...)" ;;
        access.address) [[ $v =~ ^[A-Za-z0-9.-]+$ ]] || die "'$v' is not a DNS name or IPv4 address" ;;
        access.tailscale.tags) [[ $v =~ ^tag:[A-Za-z0-9-]+$ ]] || die "'$v' is not a tailnet tag (tag:...)" ;;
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
      unset) f='delpaths([$P])' ;;
      add) f='(getpath($P) // []) as $l | if any($l[]; . == $x) then . else setpath($P; $l + [$x]) end' ;;
      *) f='setpath($P; (getpath($P) // []) - [$x])' ;;
    esac
    f='($b + ($p | split("."))) as $P | '$f
    if [ "$rs" = machine ]; then
      if [ "$file" = "$HOSTS" ]; then f="$f | .[\$n] |= prune"; else f="$f | prune"; fi
    fi
    # A tag nothing is set for leaves no trace either.
    if [ "$rs" = tag ]; then f="$f | .tagged |= prune | if .tagged == {} then del(.tagged) else . end"; fi
    write "$file" "$PRUNE $f" --argjson b "$base" --arg p "$st" --argjson x "$json" --arg n "$name"
    echo "fleet-config: ${rs/site/fleet-wide} ${name:+$name }$st: $3" >&2
    ;;

  kinds) # for the add journey: the first word is the kind
    echo "open      the fleet sends its part; you change the rest on it, in /etc/nixos (personal, development)"
    echo "sealed    only the fleet changes it, from this repo (servers, labs, CI/CD)"
    echo "local     installed once, then on its own: nothing more from the fleet"
    ;;

  add-host) # NAME ENCRYPT(yes|no) [KIND(open|sealed|local)]
    n=$1 kind=${3:-open}
    kind=${kind%% *}
    [[ $n =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || die "'$n' is not a host name (a-z, 0-9 and -)"
    [[ $n != managed && $n != local ]] || die "'$n' is the name of a folder in hosts/: choose another"
    names machines | grep -xF -- "$n" >/dev/null && die "'$n' is already a machine"
    case $kind in
      open | sealed) d=hosts/managed/$n ;;
      local) d=hosts/local/$n ;;
      *) die "'$kind' is not open, sealed or local" ;;
    esac
    mkdir -p "$d"
    jq -n --arg enc "${2:-yes}" --arg kind "$kind" \
      '(if $kind == "sealed" then {sealed: true} else {} end) + (if $enc == "yes" then {} else {disk: {encrypt: false}} end)' >"$d/host.json"
    starting_files "$d"
    echo "fleet-config: added $d ($kind)" >&2
    ;;

  remove-host) # NAME
    n=$1
    [[ $n =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || die "'$n' is not a host name"
    names machines | grep -xF -- "$n" >/dev/null || die "no machine '$n'"
    if legacy "$n"; then write "$HOSTS" 'del(.[$n])' --arg n "$n"; fi
    rm -rf "hosts/managed/$n" "hosts/local/$n" "hosts/$n"
    drop_secret "tailcat-key-$n"
    rm -f "secrets/hosts/$n.yaml"
    ;;

  migrate) # the first layout (hosts.json, hosts/<name>/) into hosts/managed/<name>/, sealed as before
    moved=0
    for n in $(legacy_names | grep -vxE 'managed|local' | sort -u); do
      if hostdir "$n" >/dev/null; then die "$n is in hosts.json and in hosts/managed or hosts/local: keep one"; fi
      d=hosts/managed/$n
      mkdir -p "$d"
      if [ -d "hosts/$n" ]; then
        for f in "hosts/$n"/* "hosts/$n"/.[!.]*; do [ ! -e "$f" ] || mv "$f" "$d/"; done
        rmdir "hosts/$n"
      fi
      # Its NixOS module keeps its name (default.nix): configuration.nix imports it.
      if [ -f "$d/default.nix" ]; then starting_files "$d" ./default.nix; else starting_files "$d"; fi
      { if legacy "$n"; then jq --arg n "$n" '.[$n]' "$HOSTS"; else echo '{}'; fi; } |
        jq 'if has("sealed") then . else {sealed: true} + . end' >"$d/host.json"
      echo "fleet-config: $n -> $d (sealed, as it was)" >&2
      moved=$((moved + 1))
    done
    [ "$moved" -gt 0 ] || die "nothing to move: no hosts.json, and no hosts/<name>/default.nix"
    rm -f "$HOSTS"
    echo "fleet-config: moved $moved machine(s); what they build is unchanged (nix flake check)" >&2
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

  secrets) # the secrets this fleet needs (what its machines declare), and whether each is stored:
    # <name>, or <machine>:<name> for a machine's own. Then those you may store, but need not.
    system=$(nix eval --impure --raw --expr builtins.currentSystem)
    all=$(nix eval --json ".#legacyPackages.$system.fleet" --apply 'f: { inherit (f) secrets ownSecrets; tailnet = builtins.filter (n: f.facts.${n}.tailscale) (builtins.attrNames f.facts); }')
    state() { # FILE NAME WHEN-NOT-STORED: sops leaves the names readable, so this needs no key
      if [ -f "$1" ] && grep -q "^$2:" "$1"; then echo stored; else echo "$3"; fi
    }
    line() { printf '%-34s [%s]\n' "$1" "$2"; }
    jq -r '.secrets[]' <<<"$all" | while read -r k; do
      f=secrets/common.yaml
      [ "$k" != tailscale-oauth-secret ] || f=secrets/admin.yaml
      line "$k" "$(state "$f" "$k" MISSING)"
    done
    jq -r '.ownSecrets | to_entries[] | .key as $h | .value[] | "\($h) \(.)"' <<<"$all" | while read -r h k; do
      line "$h:$k" "$(state "secrets/hosts/$h.yaml" "$k" MISSING)"
    done
    # A machine may have a Tailscale key of its own, instead of one fleet has issued.
    jq -r '(.ownSecrets) as $o | .tailnet[] | select(($o[.] // []) | index("tailscale-auth-key") | not)' <<<"$all" | while read -r h; do
      line "$h:tailscale-auth-key" "$(state "secrets/hosts/$h.yaml" tailscale-auth-key optional)"
    done
    ;;

  encrypted) # HOST: its name, if fleet install will ask for its disk passphrase
    system=$(nix eval --impure --raw --expr builtins.currentSystem)
    [ "$(nix eval --raw ".#legacyPackages.$system.fleet.facts.\"$1\".encrypt" --apply 'e: if e then "yes" else "no"' 2>/dev/null)" != yes ] || echo "$1"
    ;;

  keychoices) keychoices ;;
  names) names "$1" ;;
  *) die "unknown command '$cmd'" ;;
esac
