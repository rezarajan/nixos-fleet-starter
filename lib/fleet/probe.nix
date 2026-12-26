# fleet-probe <rt> <host> <deploy-user> <seconds> [arrived]: how far the machine of this session is,
# as one word on standard output. A `fleet install` can be started again at any time, from any
# computer: this is how it knows what is left to do. Waits until something answers.
#
#   system      some Linux that is not the fleet's installer: nothing has been done yet
#   waiting     in maintenance mode, with nothing to do
#   installing  in maintenance mode, installing <host> (or stopped halfway, or failed)
#   other       in maintenance mode, installing another machine
#   spent       it started its image once more, after that installed it
#   installed   <host>'s own system runs, and only its access is left to verify
#
# With "arrived" it waits for the restart that ends an install: until the system is there
# (installed), or the image has come up again (spent, waiting).
#
# What maintenance mode says of itself is left in <rt>/status.json, what the installed system was
# told about its install in <rt>/installed.json.
{
  writeShellApplication,
  coreutils,
  jq,
  fleet-on,
}:
writeShellApplication {
  name = "fleet-probe";
  runtimeInputs = [
    coreutils
    jq
    fleet-on
  ];
  text = ''
    rt=$1 host=$2 deploy=$3 seconds=$4 arrived=''${5:-}
    deadline=$(( $(date +%s) + seconds ))
    # Each check has its own limit: through a NAT or a port forward, a machine that is still
    # booting (or waits for its disk passphrase) can accept the connection and never answer.
    ask() { timeout 60 fleet-on "$rt" "$@" 2>"$rt/why"; }
    said=
    why() {
      local w
      case $(cat "$rt/why") in
        *"Permission denied"*) w="it answers, but does not let $1 in with the fleet's key" ;;
        *"no route"*) w="nothing answers yet on its routes" ;;
        *) w="it does not answer yet" ;;
      esac
      [ "$w" = "$said" ] || { echo "    - $w" >&2; said=$w; }
    }
    while :; do
      if ask root 'if [ -e /etc/fleet-installer ]; then fleet-maintenance status 2>/dev/null || echo "{}"; else echo system; fi' >"$rt/status.json"; then
        if [ "$(head -c 6 "$rt/status.json")" = system ]; then
          # A system that lets root in, which may be the one just installed.
          ask root 'cat /var/lib/fleet-provision/install.json 2>/dev/null' >"$rt/installed.json" || true
          if [ "$(jq -r .host "$rt/installed.json" 2>/dev/null)" = "$host" ]; then echo installed; exit 0; fi
          [ -n "$arrived" ] || { echo system; exit 0; }
        else
          IFS=$'\t' read -r stage for < <(jq -r '[.install.stage // "waiting", .install.host // "-"] | @tsv' "$rt/status.json")
          case $stage:$for in
            waiting:*) echo waiting; exit 0 ;;
            # It starts its own disk by itself in a moment, or has to be helped.
            spent:*) [ "$(jq -r '.install.starting // false' "$rt/status.json")" = true ] && [ -n "$arrived" ] || { echo spent; exit 0; } ;;
            reboot:"$host" | handover:"$host") [ -n "$arrived" ] || { echo installing; exit 0; } ;;
            *:"$host") echo installing; exit 0 ;;
            *) echo other; exit 0 ;;
          esac
        fi
      fi
      if ask "$deploy" 'cat /var/lib/fleet-provision/install.json' >"$rt/installed.json" &&
        [ "$(jq -r .host "$rt/installed.json" 2>/dev/null)" = "$host" ]; then
        echo installed; exit 0
      fi
      if [ -n "$arrived" ]; then why "$deploy"; else why root; fi
      [ "$(date +%s)" -lt "$deadline" ] || exit 1
      sleep 3
    done
  '';
}
