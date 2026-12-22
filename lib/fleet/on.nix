# Running things on the machine of a fleet session (<rt> from fleet-session).
#
#   fleet-on   <rt> <user> <command>          as <user>; anyone but root runs it with sudo.
#                                             stdin is passed through, so files can be piped in.
#   fleet-wait <rt> <user> up|gone <seconds>  until the machine answers (or stops answering).
{ writeShellApplication, coreutils }:
{
  fleet-on = writeShellApplication {
    name = "fleet-on";
    text = ''
      rt=$1 user=$2; shift 2
      if [ "$user" = root ]; then
        exec "$rt/conn/bin/ssh" -l root fleet-target "$*"
      else
        exec "$rt/conn/bin/ssh" -l "$user" fleet-target "sudo -n sh -c $(printf %q "$*")"
      fi
    '';
  };

  fleet-wait = writeShellApplication {
    name = "fleet-wait";
    runtimeInputs = [ coreutils ];
    text = ''
      rt=$1 user=$2 want=$3 seconds=$4 err=
      deadline=$(( $(date +%s) + seconds ))
      # Each check has its own limit: through a NAT or a port forward, a machine that is still
      # booting (or waiting for its disk passphrase) can accept the connection and never answer.
      answers() { err=$(timeout 60 "$rt/conn/bin/ssh" -l "$user" fleet-target true 2>&1 >/dev/null); }
      said=
      # Why it does not answer yet, each time that changes: a long wait says what it waits for.
      why() {
        local w
        case $err in
          *"Permission denied"*) w="it answers, but does not let $user in with the fleet's key" ;;
          *"no route"*) w="nothing answers yet on its routes" ;;
          *) w="it does not answer yet" ;;
        esac
        [ "$w" = "$said" ] || { echo "    - $w" >&2; said=$w; }
      }
      while :; do
        if answers; then [ "$want" = up ] && exit 0
        else
          [ "$want" = gone ] && exit 0
          why
        fi
        [ "$(date +%s)" -lt "$deadline" ] || exit 1
        sleep 3
      done
    '';
  };
}
