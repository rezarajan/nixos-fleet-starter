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
      rt=$1 user=$2 want=$3 seconds=$4
      deadline=$(( $(date +%s) + seconds ))
      answers() { "$rt/conn/bin/ssh" -l "$user" fleet-target true 2>/dev/null; }
      while :; do
        if answers; then [ "$want" = up ] && exit 0
        else [ "$want" = gone ] && exit 0; fi
        [ "$(date +%s)" -lt "$deadline" ] || exit 1
        sleep 3
      done
    '';
  };
}
