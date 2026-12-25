# The journeys, run as you run them, with the answers given up front (fleet NAME name=value
# --yes) and the secrets typed on stdin: new, init, setup, add, set, user-add, user-remove,
# wifi-add, wifi-remove, secret, remove. The repo they leave must match tests/journeys/expected
# (your keys aside), which the `journeys-result` check evaluates. Run by the `journeys` check
# (flake.nix), with tests/nix.sh as nix. Then tests/terminal.py drives `fleet set` in a terminal.
set -euo pipefail
run() { echo "== fleet $*" >&2; fleet-guide "$@" --yes; }
refused() { echo "== fleet $* (must be refused)" >&2; if fleet-guide "$@" --yes; then echo "FAIL: it ran" >&2; exit 1; fi; }
fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$HOME/.ssh" && ssh-keygen -q -t ed25519 -N "" -f "$HOME/.ssh/id_ed25519" -C test
key=$HOME/.config/sops/age/keys.txt # made by setup

# The canonical start: a repo from the template, then init, then setup (which needs init).
cd "$HOME" && nix flake new -t fleet bare && cd bare
refused setup "key=$key" "sshkey=$HOME/.ssh/id_ed25519" timezone=UTC region=301 people= wifi=
run init vcs=jj
[ -d .jj ] && [ -d .git ] || fail "init did not start jj (colocated)"

# `new` does both, from outside a fleet repo.
cd "$HOME" && run new dir=my-fleet vcs=git && cd my-fleet
[ -d .git ] || fail "new did not start git"

"$FLEET_SEED_TAILCAT" "$HOME/.cache" # its relay regions, offline
printf '%s\n' tskey-client-first pw-alice pw-alice wifi-pass |
  run setup "key=$key" "sshkey=$HOME/.ssh/id_ed25519" timezone=America/New_York region=301 people=alice wifi=Office
# Nix sees only what git knows: the secrets setup stored must be tracked.
git ls-files --error-unmatch secrets/common.yaml >/dev/null || fail "setup left secrets/common.yaml untracked: Nix cannot see it"
run add host=pc kind=sealed encrypt=no
run add host=office-1 "kind=open      the fleet sends its part" encrypt=yes
run add host=kiosk kind=local encrypt=no
refused add host=pc kind=open encrypt=no
[ -f hosts/managed/office-1/configuration.nix ] && [ -f hosts/local/kiosk/hardware-configuration.nix ] ||
  fail "add did not make the machines' folders"
run set "target=machine pc" "setting=access.ssh.enable" "value=set true"
# The image holds the machine's keys: never written inside the repo, where git would take it.
refused image host=pc "out=$PWD/pc.img"
refused image host=pc "out=$PWD/hosts/pc.img"
[ ! -e pc.img ] && [ ! -e hosts/pc.img ] || fail "image wrote into the fleet repo"
run set target=fleet-wide setting=keyboardLayout "value=set de"
run set "target=user admin" setting=sshKeys "value=add ssh-ed25519 AAAAtyped typed"
run user-add user=bob isadmin=yes haspw=no userkey=none
printf '%s\n' pw-carol pw-carol |
  run user-add user=carol isadmin=no haspw=default "userkey=add $HOME/.ssh/id_ed25519.pub"
refused user-remove user=carol sure_user=no
run user-remove user=carol sure_user=yes
printf '%s\n' guest-pass | run wifi-add network=guest "ssid=Guest Wi-Fi" hidden=yes
run wifi-remove network=guest
printf '%s\n' tskey-second | run secret "secret=tailscale-auth-key [stored]"
# What issues the machines' keys: the admins' alone, and only if it is what it should be.
[ "$(SOPS_AGE_KEY_FILE=$key sops decrypt --extract '["tailscale-oauth-secret"]' secrets/admin.yaml)" = tskey-client-first ] ||
  fail "setup did not store the OAuth client secret in secrets/admin.yaml"
printf '%s\n' tskey-auth-wrong | refused secret "secret=tailscale-oauth-secret [stored]"
# A tag: a machine gets it, then it is a target like any other, until nothing is set for it.
refused set "target=tag lab" setting=desktop.enable "value=set false"
run set "target=machine pc" setting=tags "value=add lab"
run set "target=tag lab" setting=desktop.enable "value=set false"
[ "$(jq -c .tagged site.json)" = '{"lab":{"desktop":{"enable":false}}}' ] || fail "the tag's setting is not in site.json"
run set "target=tag lab" setting=desktop.enable value=unset
run set "target=machine pc" setting=tags value=unset
# One machine's own Tailscale key, over the fleet's.
printf '%s\n' tskey-auth-pc | run secret "secret=pc:tailscale-auth-key [optional]"
[ "$(SOPS_AGE_KEY_FILE=$key sops decrypt --extract '["tailscale-auth-key"]' secrets/hosts/pc.yaml)" = tskey-auth-pc ] ||
  fail "pc's own Tailscale key is not in secrets/hosts/pc.yaml"
refused remove host=office-1 sure_host=no
run remove host=office-1 sure_host=yes
run remove host=kiosk sure_host=yes
[ ! -e hosts/managed/office-1 ] && [ ! -e hosts/local/kiosk ] || fail "remove left a machine's folder"

# The secrets: tracked (Nix sees only what git knows), what was typed last, nothing removed.
git ls-files --error-unmatch secrets/common.yaml >/dev/null || fail "secrets/common.yaml is not tracked: Nix cannot see it"
secret() { SOPS_AGE_KEY_FILE=$key sops decrypt --extract "[\"$1\"]" secrets/common.yaml 2>/dev/null; }
[ "$(secret tailscale-auth-key)" = tskey-second ] || fail "tailscale-auth-key is not the last one typed"
[ "$(secret wifi-main)" = wifi-pass ] || fail "wifi-main is wrong"
[[ $(secret password-hash-alice) == \$y\$* ]] || fail "alice's password is not a yescrypt hash"
! secret password-hash-carol >/dev/null || fail "carol's password stayed after she was removed"
! secret wifi-guest >/dev/null || fail "the guest Wi-Fi passphrase stayed after it was removed"

# The settings, with your keys in place of the ones made here.
mask() {
  jq -S --arg age "$(age-keygen -y "$key")" --arg ssh "$(cat "$HOME/.ssh/id_ed25519.pub")" \
    'walk(if . == $age then "YOUR_AGE_KEY" elif . == $ssh then "YOUR_SSH_KEY" else . end)' "$1"
}
for f in site.json hosts/managed/pc/host.json; do
  diff -u <(jq -S . "$FLEET_EXPECTED/$f") <(mask "$f") || fail "$f is not tests/journeys/expected/$f"
done
for f in configuration.nix hardware-configuration.nix; do
  diff -u "$FLEET_EXPECTED/hosts/managed/pc/$f" "hosts/managed/pc/$f" || fail "hosts/managed/pc/$f is not the expected one"
done
echo "journeys: all ran, and left the expected repo"

# The same guide in a terminal: the form, its searches and going back (tests/terminal.py).
python3 "$FLEET_TERMINAL_TEST" "$(command -v fleet-guide)" "$PWD"
[ "$(jq -r .keyboardLayout site.json)" = fr ] || fail "fleet set in a terminal did not set keyboardLayout"
