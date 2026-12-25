# How a machine gets its Tailscale key (lib/fleet/authkey.nix), offline: api.py stands in for
# Tailscale's API, and refuses what the real one does. Run by the `authkey` check (flake.nix),
# with $FAKE_API and real sops and age.
set -euo pipefail
fail() { echo "FAIL: $*" >&2; cat log requests >&2 2>/dev/null || true; exit 1; }
age-keygen -o key.txt 2>/dev/null
export SOPS_AGE_KEY_FILE=$PWD/key.txt
admin=$(age-keygen -y key.txt)
mkdir -p repo/secrets/hosts
store() { printf '%s: %s\n' "$2" "$3" | sops encrypt --age "$admin" --input-type yaml --output-type yaml --filename-override x.yaml /dev/stdin >"repo/secrets/$1"; }

python3 "$FAKE_API" requests port & api=$!
trap 'kill $api' EXIT
for _ in $(seq 50); do [ -s port ] && break; sleep 0.1; done
FLEET_TAILSCALE_API=http://127.0.0.1:$(cat port); export FLEET_TAILSCALE_API

# issue: what the machine gets, from a new session.
issue() { rm -rf rt; mkdir -p rt/id; : >requests; fleet-authkey "$PWD/rt" "$PWD/repo" web-1 86400 false tag:fleet,tag:server "${client:-}" 2>log; }
got() { [ "$(cat rt/id/tailscale-auth-key 2>/dev/null)" = "$1" ] || fail "the machine's key is not $1"; }

if issue; then fail "it went on with no way to get a key"; fi
grep -q "set-secret value tailscale-oauth-secret" log || fail "it does not say what to do"

# Issued with the admins' OAuth client: for one device, for good, pre-approved, tagged.
store admin.yaml tailscale-oauth-secret tskey-client-good
issue || fail "no key issued"
got tskey-auth-issued
grep -qxF 'POST /api/v2/oauth/token client_id=fleet&client_secret=tskey-client-good' requests || fail "wrong token request"
[ "$(sed -n 's|^POST /api/v2/tailnet/-/keys ||p' requests | jq -cS .)" = \
  '{"capabilities":{"devices":{"create":{"ephemeral":false,"preauthorized":true,"reusable":false,"tags":["tag:fleet","tag:server"]}}},"expirySeconds":86400}' ] ||
  fail "wrong key request"

# A token of an issuer the tailnet trusts, and no secret at all.
rm repo/secrets/admin.yaml
client=ci TS_ID_TOKEN=good.jwt issue || fail "no key issued for a trusted issuer's token"
got tskey-auth-issued
grep -qxF 'POST /api/v2/oauth/token-exchange client_id=ci&jwt=good.jwt' requests || fail "wrong token exchange"

# Refused: Tailscale's own reason is shown, and no key is left behind.
store admin.yaml tailscale-oauth-secret tskey-client-revoked
if issue; then fail "it went on although Tailscale refused"; fi
grep -q "API token invalid" log || fail "it does not give Tailscale's reason"
[ ! -s rt/id/tailscale-auth-key ] || fail "it left a key behind"

# Stored keys come first, and then Tailscale is not asked: the fleet's, and over it the machine's.
store common.yaml tailscale-auth-key tskey-auth-fleet
issue || fail "refused, with a key stored for the fleet"
[ ! -e rt/id/tailscale-auth-key ] || fail "the fleet's key needs no copy: the machine decrypts it"
store hosts/web-1.yaml tailscale-auth-key tskey-auth-own
issue || fail "refused, with a key of its own"
got tskey-auth-own
[ ! -s requests ] || fail "it asked Tailscale although a key is stored"
echo "authkey: issued, by a trusted issuer, refused, and stored"
