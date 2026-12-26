# fleet-authkey <rt> <flake> <host> <lifetime> <reusable:true|false> <tags> [<client id>]: the
# Tailscale auth key this machine joins the tailnet with, in <rt>/id/tailscale-auth-key. In this order:
#
#   1. its own: tailscale-auth-key in secrets/hosts/<host>.yaml (set-secret --host)
#   2. the fleet's: tailscale-auth-key in secrets/common.yaml. An installed machine decrypts that
#      one itself; for maintenance mode, which decrypts nothing, it is in <rt>/id/tailscale-common-key
#   3. issued now, by Tailscale, for this machine: pre-approved, with the tags (comma-separated),
#      good for <lifetime> seconds, and for one device unless reusable. fleet proves itself with
#        - the OAuth client secret in secrets/admin.yaml, which only the admins can decrypt, or
#        - a token of an issuer the tailnet trusts (workload identity federation), in
#          TS_ID_TOKEN, for the client id. Nothing secret is stored anywhere then.
#
# Secrets go to curl in files in <rt> (RAM), never on a command line.
{
  writeShellApplication,
  coreutils,
  curl,
  gnugrep,
  jq,
  sops,
  agePlugins,
}:
writeShellApplication {
  name = "fleet-authkey";
  runtimeInputs = [
    coreutils
    curl
    gnugrep
    jq
    sops
  ]
  ++ agePlugins;
  text = ''
    rt=$1 flake=$2 host=$3 lifetime=$4 reusable=$5 tags=$6 client=''${7:-}
    umask 077
    out=$rt/id/tailscale-auth-key
    own=$flake/secrets/hosts/$host.yaml common=$flake/secrets/common.yaml admin=$flake/secrets/admin.yaml
    api=''${FLEET_TAILSCALE_API:-https://api.tailscale.com}
    has() { [ -f "$1" ] && grep -q "^$2:" "$1"; }

    if has "$own" tailscale-auth-key; then
      sops decrypt --extract '["tailscale-auth-key"]' "$own" >"$out"
      exit 0
    fi
    if has "$common" tailscale-auth-key; then
      sops decrypt --extract '["tailscale-auth-key"]' "$common" >"$rt/id/tailscale-common-key"
      exit 0
    fi

    # post PATH CURL-ARGS...: the answer in $rt/answer, or Tailscale's reason and stop.
    post() {
      local path=$1 status
      shift
      status=$(curl -sS --max-time 30 --retry 3 -o "$rt/answer" -w '%{http_code}' "$@" "$api$path") ||
        { echo "fleet: could not reach $api to issue $host's Tailscale key" >&2; exit 1; }
      case $status in 2??) return 0 ;; esac
      echo "fleet: Tailscale did not issue $host's key ($status): $(jq -r '.message // .error_description // .error // empty' "$rt/answer" 2>/dev/null)" >&2
      echo "  Its OAuth client needs the scope auth_keys (write), and the tags $tags (or a tag that owns them, in tagOwners)" >&2
      exit 1
    }
    if [ -n "''${TS_ID_TOKEN:-}" ] && [ -n "$client" ]; then
      printf '%s' "$TS_ID_TOKEN" >"$rt/credential"
      post /api/v2/oauth/token-exchange --data-urlencode "client_id=$client" --data-urlencode "jwt@$rt/credential"
    elif has "$admin" tailscale-oauth-secret; then
      sops decrypt --extract '["tailscale-oauth-secret"]' "$admin" | tr -d '\n' >"$rt/credential"
      # Tailscale knows the client by its secret, and ignores the id.
      post /api/v2/oauth/token --data-urlencode "client_id=fleet" --data-urlencode "client_secret@$rt/credential"
    else
      echo "fleet: $host has no way to join the tailnet. Either let fleet issue its key:" >&2
      echo "  set-secret value tailscale-oauth-secret    (an OAuth client: scope auth_keys, tags $tags)" >&2
      echo "or give it one: set-secret --host $host value tailscale-auth-key" >&2
      exit 1
    fi
    jq -er '"Authorization: Bearer " + .access_token' "$rt/answer" >"$rt/authorization" ||
      { echo "fleet: Tailscale's answer holds no access token" >&2; exit 1; }
    jq -n --arg tags "$tags" --argjson reusable "$reusable" --argjson lifetime "$lifetime" '
      {capabilities: {devices: {create: {reusable: $reusable, ephemeral: false, preauthorized: true, tags: ($tags | split(","))}}},
       expirySeconds: $lifetime}' >"$rt/request"
    post /api/v2/tailnet/-/keys -H "@$rt/authorization" -H "Content-Type: application/json" --data-binary "@$rt/request"
    jq -er .key "$rt/answer" >"$out" || { echo "fleet: Tailscale's answer holds no key" >&2; exit 1; }
    echo "    ✓ Tailscale issued a key for $host ($tags)" >&2
  '';
}
