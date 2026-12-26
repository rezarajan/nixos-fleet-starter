# fleet-carry <rt> <flake> <host> <wifi> <dir>: who a machine is, as maintenance mode reads it
# (installer/maintenance.nix lists the files), into <dir>. Both ways into maintenance mode take it
# along: an image (image.nix), and the switch from a running system (switch.nix).
#
#   <host>   "": any machine, which then names itself
#   <wifi>   the machine's Wi-Fi networks (fleet.wifi, as JSON). Their passphrases are in the
#            fleet's secrets, and the machine gets those of its own networks only
{
  writeShellApplication,
  coreutils,
  gnugrep,
  jq,
  sops,
  agePlugins,
}:
writeShellApplication {
  name = "fleet-carry";
  runtimeInputs = [
    coreutils
    gnugrep
    jq
    sops
  ]
  ++ agePlugins;
  text = ''
    rt=$1 flake=$2 host=$3 wifi=$4 dir=$5
    umask 077
    mkdir -p "$dir/ssh"
    [ -z "$host" ] || echo "$host" >"$dir/hostname"
    # Any machine makes a host key of its own.
    [ -z "$host" ] || cp "$rt/id/ssh_host_ed25519_key" "$rt/id/ssh_host_ed25519_key.pub" "$dir/ssh/"
    cp "$rt/id/provision_key.pub" "$dir/ssh/authorized_keys"
    # It stays one tailnet device, whichever way and however often it gets here. (Any machine: the
    # image has a secret of its own, image.nix.)
    [ -z "$host" ] || cp "$rt/id/machine-seed" "$dir/machine-seed"
    for key in tailscale-auth-key tailscale-common-key; do
      [ ! -s "$rt/id/$key" ] || { cp "$rt/id/$key" "$dir/tailscale-auth-key"; break; }
    done
    if [ -n "$host" ] && [ -s "$rt/address" ]; then
      mkdir -p "$dir/tailcat"
      cp "$rt/id/tailcat/server.private.json" "$rt/id/tailcat/allow" "$rt/address" "$dir/tailcat/"
    fi

    # iwd's own files. It names each after the SSID, or "=" and its hex bytes when the SSID has
    # other characters.
    [ "$wifi" != "{}" ] || exit 0
    secrets=$flake/secrets/common.yaml
    [ -f "$secrets" ] || { echo "fleet: the Wi-Fi passphrases are not stored yet (set-secret value wifi-<name>)" >&2; exit 1; }
    sops decrypt --output-type json "$secrets" >"$rt/secrets.json"
    mkdir -p "$dir/wifi"
    jq -r 'to_entries[] | [.key, (.value.hidden | tostring), .value.ssid] | @tsv' <<<"$wifi" >"$rt/wifi"
    while IFS=$'\t' read -r name hidden ssid; do
      psk=$(jq -r --arg n "wifi-$name" '.[$n] // empty' "$rt/secrets.json")
      [ -n "$psk" ] || { echo "fleet: no passphrase for the Wi-Fi network $name: set-secret value wifi-$name" >&2; exit 1; }
      if printf '%s' "$ssid" | LC_ALL=C grep -qx '[A-Za-z0-9 _-]*'; then file=$ssid
      else file="=$(printf '%s' "$ssid" | od -An -tx1 | tr -d ' \n')"; fi
      {
        printf '[Security]\nPassphrase=%s\n' "$psk"
        [ "$hidden" != true ] || printf '[Settings]\nHidden=true\n'
      } >"$dir/wifi/$file.psk"
    done <"$rt/wifi"
    rm -f "$rt/secrets.json"
  '';
}
