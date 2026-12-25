# fleet-verify <rt> <host> <deploy-user> <tailscale:0|1> <ssh-lan:0|1> <in-person:0|1> <desktop:0|1> [<address>]
# Tries each access path the machine should end up with, on its own, from here: no fallback
# to Tailcat. Succeeds if every path that can be checked from here works.
#   tailscale   Tailscale SSH as the deploy user, and sudo works
#   ssh-lan     OpenSSH on its access.address or one of its LAN addresses (if reachable from here)
#   in-person   no remote path: the system is up and the login screen runs (without a desktop: a console login)
{
  writeShellApplication,
  openssh,
  coreutils,
  gawk,
  fleet-on,
}:
writeShellApplication {
  name = "fleet-verify";
  runtimeInputs = [
    openssh
    coreutils
    gawk
    fleet-on
  ];
  text = ''
    rt=$1 host=$2 deploy=$3 tailscale=$4 sshLan=$5 inPerson=$6
    if [ "$7" = 1 ]; then login=display-manager; else login=getty.target; fi
    direct() { timeout 60 ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
                 -o LogLevel=ERROR -o BatchMode=yes -o ConnectTimeout=20 "$@"; }
    ok() { echo "    ✓ $*" >&2; }
    bad() { echo "    ! $*" >&2; failed=1; }
    failed=0

    if [ "$tailscale" = 1 ]; then
      if direct "$deploy@$host" sudo -n true; then ok "Tailscale: $deploy@$host, sudo works"
      else bad "Tailscale: cannot log in as $deploy@$host (does the tailnet SSH policy allow $deploy?)"; fi
    fi
    if [ "$sshLan" = 1 ]; then
      reached=0
      for ip in ''${8:-} $(fleet-on "$rt" "$deploy" "ip -4 -o addr show scope global | grep -v tailscale" | awk '{print $4}' | cut -d/ -f1); do
        if direct "$deploy@$ip" true 2>/dev/null; then ok "OpenSSH: $deploy@$ip"; reached=1; break; fi
      done
      # Not on the same network as the machine: nothing to prove from here.
      [ "$reached" = 1 ] || echo "    - OpenSSH: not reachable from here on its LAN (fine if you are elsewhere)" >&2
    fi
    if [ "$inPerson" = 1 ]; then
      if fleet-on "$rt" "$deploy" "case \$(systemctl is-system-running --wait) in running|degraded) systemctl -q is-active $login ;; *) false ;; esac"
      then ok "in person: system up, login screen running"
      else bad "in person: system or login screen not up"; fi
    fi
    exit "$failed"
  '';
}
