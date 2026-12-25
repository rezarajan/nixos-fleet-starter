# set-secret: write one secret into secrets/common.yaml without it ever being displayed.
#
#   set-secret password <user>   ask for <user>'s password, hash it, store `password-hash-<user>`
#   set-secret value <name>      ask for a secret value, store it as-is (e.g. tailscale-auth-key)
#   set-secret --host <machine> value <name>
#                                the same, into secrets/hosts/<machine>.yaml: only that machine
#                                (and the admins) can decrypt it. Its configuration.nix uses it:
#                                sops.secrets.<name>.sopsFile = hostSecretsFile;
#
# tailscale-oauth-secret (what fleet issues the machines' Tailscale keys with) goes into
# secrets/admin.yaml, which only the admins can decrypt, never a machine.
#
# How the secret is kept off everything it could leak through:
#   - typed with echo off, so it is never shown and never in shell history; nothing to paste,
#     so it never touches a clipboard
#   - held only in a shell variable, and passed between programs through pipes, so it is
#     not in any command line (`ps`), environment variable or temporary file
#   - written to disk only after sops has encrypted it
#
# The guided fleet asks for secrets on its form and passes each as a file in $FLEET_SECRETS
# (private, on tmpfs, deleted when it is done): $FLEET_SECRETS/<name> (for a password, its
# key: password-hash-<user>) is used instead of asking.
#
# Needs your age key, like any other `sops` command (see README, step 3).

file="${SECRETS_FILE:-secrets/common.yaml}" from=""

die() { echo "set-secret: $*" >&2; exit 1; }

usage() {
  echo "usage: set-secret password <user>" >&2
  echo "       set-secret [--host <machine>] value <name>" >&2
  exit 2
}

if [ "${1:-}" = --host ]; then
  [ "${3:-}" = value ] || usage # people, and so passwords, are the whole fleet's
  # A name that is no machine's would make a file that nothing ever reads.
  if [ ! -f "hosts/managed/$2/host.json" ] && [ ! -f "hosts/local/$2/host.json" ]; then
    die "no machine '$2' in hosts/managed or hosts/local (run this in the fleet repo)"
  fi
  file="secrets/hosts/$2.yaml" from="$2:" # its name in $FLEET_SECRETS: <machine>:<name>
  mkdir -p secrets/hosts
  shift 2
fi
[ $# -eq 2 ] || usage
mode="$1"
target="$2"
if [ "$mode $target" = "value tailscale-oauth-secret" ]; then
  [ "${file#secrets/hosts/}" = "$file" ] || die "$target is the admins', never a machine's: leave out --host"
  file="secrets/admin.yaml"
fi
case "$target" in
  '' | *[!A-Za-z0-9._-]*) die "'$target' is not a valid name (letters, digits, . _ - only)" ;;
esac

# Read a line with echo off into $REPLY: from the guided fleet's form, or typed. The prompt
# goes to stderr, and only when typing at a terminal.
ask() {
  if [ -s "${FLEET_SECRETS:-/nonexistent}/$from$key" ]; then
    IFS= read -r REPLY <"$FLEET_SECRETS/$from$key" || [ -n "$REPLY" ]
  elif [ -t 0 ]; then
    IFS= read -rsp "$1" REPLY </dev/tty
    echo >&2
  else
    IFS= read -r REPLY
  fi
}

case "$mode" in
  password)
    key="password-hash-$target"
    ask "Password for $target: "
    pw="$REPLY"
    [ -n "$pw" ] || die "empty password"
    ask "Repeat password: "
    pw2="$REPLY"
    [ "$pw" = "$pw2" ] || die "the two entries differ; nothing was changed"
    # printf is a shell builtin (no command line to leak); mkpasswd reads the password on stdin.
    value="$(printf '%s' "$pw" | mkpasswd --method=yescrypt --stdin)"
    unset pw pw2 REPLY
    ;;
  value)
    key="$target"
    ask "Value for $key: "
    value="$REPLY"
    unset REPLY
    [ -n "$value" ] || die "empty value"
    case "$key:$value" in
      tailscale-oauth-secret:tskey-client-*) ;;
      tailscale-oauth-secret:*) die "that is not an OAuth client secret (tskey-client-...); nothing was changed" ;;
    esac
    ;;
  *) usage ;;
esac

# Rebuild the file through pipes: decrypt -> replace one top-level key -> re-encrypt.
# Line 1 of the stream is the new value, line 2 a separator, the rest is the old file.
tmp="$file.new.$$"
trap 'rm -f "$tmp"' EXIT
{
  printf '%s\n' "$value"
  printf '%s\n' '---'
  if [ -e "$file" ]; then sops decrypt "$file"; fi
} | awk -v name="$key" '
  NR == 1 { v = $0; gsub(/\x27/, "\x27\x27", v); next }
  NR == 2 { next }
  index($0, name ":") == 1 { next }
  { print }
  END { print name ": \x27" v "\x27" }
' | sops encrypt --filename-override "$file" --input-type yaml --output-type yaml /dev/stdin >"$tmp"
unset value
mv "$tmp" "$file"
trap - EXIT
# Flakes only see files git knows about (in a jj repo too: it is colocated with git).
git add --intent-to-add -- "$file" 2>/dev/null || true
echo "Stored $key in $file" >&2
