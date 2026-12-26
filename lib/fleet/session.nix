# fleet-session: everything one `fleet` run needs to reach one machine, in a folder in RAM.
#
#   fleet-session <rt> <flake> <host> <identity-gen> <tailcat-gen> <region|0> <allowed,clients> [route...]
#
# Derives the machine's keys from the fleet seed (fleet-derive) into <rt>/id, computes its
# Tailcat address (region 0: no Tailcat) into <rt>/address, and writes <rt>/conn: an SSH
# config whose ProxyCommand (fleet-connect) tries the given routes in order, then Tailcat.
# Routes: tailscale:<name>  ssh:[user@]<address>[:port]  tailcat:<address>
{
  writeShellApplication,
  openssh,
  sops,
  tailcat,
  util-linux,
  coreutils,
  gnugrep,
  fleet-connect,
  fleet-derive,
  agePlugins,
}:
writeShellApplication {
  name = "fleet-session";
  runtimeInputs = [
    fleet-derive
    sops
    tailcat
    util-linux
    coreutils
    gnugrep
  ]
  ++ agePlugins;
  text = ''
    rt=$1 flake=$2 host=$3 idgen=$4 tcgen=$5 region=$6 allowed=$7
    shift 7
    id=$rt/id conn=$rt/conn
    mkdir -p "$id" "$conn/bin" && chmod 700 "$rt" "$id"

    seedFile=$flake/secrets/fleet.yaml
    [ -f "$seedFile" ] || { echo "fleet: no fleet seed yet; run \`fleet sync\`" >&2; exit 1; }
    seed=$(sops decrypt --extract '["seed"]' "$seedFile") # once: a hardware key may ask for a touch
    printf '%s' "$seed" | fleet-derive "$host" "$idgen" "$tcgen" "$region" "$id"

    # The key of the images that are for any machine (`fleet image --any`): one that started such
    # an image lets this in, until it is installed as the machine it becomes.
    mkdir -p "$rt/any"
    [ "$host" = _any ] || printf '%s' "$seed" | fleet-derive _any 1 1 0 "$rt/any"
    unset seed

    # Files for the new system (install.nix).
    install -d -m 755 "$rt/extra/etc/ssh"
    install -m 600 "$id/ssh_host_ed25519_key" "$rt/extra/etc/ssh/"
    install -m 644 "$id/ssh_host_ed25519_key.pub" "$rt/extra/etc/ssh/"
    # What the machine's first-mile Tailcat server needs.
    # The fleet's own client (derived from the seed), plus any extra clients from site.json.
    { cat "$id/tailcat/client.pub"; tr ',' '\n' <<<"$allowed" | grep -v '^$' || true; } > "$id/tailcat/allow"
    cp "$id/provision_key.pub" "$id/tailcat/authorized_keys"

    : > "$conn/routes"
    for r in "$@"; do
      case "$r" in
        tailscale:*) echo "tcp ''${r#tailscale:} 22" ;;
        ssh:*) a=''${r#ssh:}; a=''${a#*@}; p=22
               case "$a" in *:*) p=''${a##*:}; a=''${a%:*} ;; esac
               echo "tcp $a $p" ;;
        tailcat:*) echo "tailcat ''${r#tailcat:} $id/tailcat/client.private.json" ;;
        *) echo "fleet: unknown route '$r'" >&2; exit 2 ;;
      esac
    done >> "$conn/routes"

    if [ "$region" != 0 ]; then
      # The address of the derived key, computed with no network at all (nothing announced).
      timeout 10 unshare -rn tailcat serve --key="$id/tailcat/server.private.json" --allow=none 1 2>&1 \
        | grep -o 'tc[A-Za-z0-9_-]\{40,\}' | head -1 > "$rt/address" || true
      [ -s "$rt/address" ] || { echo "fleet: could not compute $host's Tailcat address" >&2; exit 1; }
      echo "tailcat $(cat "$rt/address") $id/tailcat/client.private.json" >> "$conn/routes"
    fi

    cat > "$conn/ssh_config" <<EOF
    Host fleet-target
      HostName fleet-target
      User root
      IdentityFile $id/provision_key
      $([ "$host" = _any ] || echo "IdentityFile $rt/any/provision_key")
      ProxyCommand ${fleet-connect}/bin/fleet-connect $conn/routes
      # Trust comes from the route (WireGuard: Tailscale or Tailcat); the host key changes at
      # every stage (old system, installer, new system), so none is remembered or compared.
      UserKnownHostsFile /dev/null
      StrictHostKeyChecking no
      LogLevel ERROR
      ConnectTimeout 30
      ServerAliveInterval 15
      ServerAliveCountMax 4
    EOF
    # `ssh` for nix: always this config.
    printf '#!/bin/sh\nexec ${openssh}/bin/ssh -F %s "$@"\n' "$conn/ssh_config" > "$conn/bin/ssh"
    chmod 700 "$conn/bin/ssh"
  '';
}
