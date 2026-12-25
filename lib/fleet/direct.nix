# fleet-direct <rt> <host> <host-key> [<route>]: a session with a machine that is installed and
# reachable on its own access path, with your SSH keys (or Tailscale SSH) and nothing from the
# fleet seed. So `fleet deploy` of a sealed machine and `fleet status` need no age key, which
# is what lets CI run them. fleet-on, fleet-wait and fleet-activate use it like any session.
#
#   <host-key>   the machine's recorded SSH host key: the only one accepted. "": the first one
#                seen is remembered (on the tailnet, which already proves who the machine is)
#   <route>      tailscale:<name> or ssh:<address>[:port], instead of its host name
{
  writeShellApplication,
  openssh,
  runtimeShell,
  coreutils,
}:
writeShellApplication {
  name = "fleet-direct";
  runtimeInputs = [ coreutils ];
  text = ''
    rt=$1 host=$2 key=$3 route=''${4:-}
    to=$host
    opts=(-o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=15 -o ServerAliveCountMax=4)
    case $route in
      "") ;;
      tailscale:*) to=''${route#tailscale:} ;;
      ssh:*)
        to=''${route#ssh:}; to=''${to#*@}
        case $to in *:*) opts+=(-p "''${to##*:}"); to=''${to%:*} ;; esac ;;
      *) echo "fleet: a sealed machine is deployed over tailscale:<name> or ssh:<address>[:port], not '$route'" >&2; exit 2 ;;
    esac
    mkdir -p "$rt/conn/bin"
    if [ -n "$key" ]; then
      echo "fleet-$host $key" >"$rt/conn/known_hosts"
      opts+=(-o HostKeyAlias="fleet-$host" -o UserKnownHostsFile="$rt/conn/known_hosts" -o StrictHostKeyChecking=yes -o HostKeyAlgorithms=ssh-ed25519)
    else
      opts+=(-o StrictHostKeyChecking=accept-new)
    fi
    # `ssh` for the other steps and for nix: they call the machine fleet-target. Its real name
    # is put in here, so that your ~/.ssh/config applies to it.
    {
      echo "#!${runtimeShell}"
      echo 'a=()'
      # shellcheck disable=SC2016 # expands in the script written here
      printf 'for x; do a+=("''${x/%%fleet-target/%s}"); done\n' "$to"
      echo "exec ${openssh}/bin/ssh $(printf '%q ' "''${opts[@]}") \"\''${a[@]}\""
    } >"$rt/conn/bin/ssh"
    chmod 700 "$rt/conn/bin/ssh"
  '';
}
