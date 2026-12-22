# fleet-activate <rt> <user> <system> test|switch [<then>]: activate a system on the machine, detached
# from this connection, and wait for the result. Detached, because restarting tailscaled
# would otherwise kill the Tailscale SSH session running the activation, halfway through.
# `test` changes nothing permanent (a reboot undoes it); `switch` also makes it the default.
# Units that fail to (re)start are reported, not fatal (switch-to-configuration exit 4).
# <then>: who can still log in once the new system is active, if <user> may no longer (the
# new system turns root's OpenSSH login off, for one): its result is read as either.
{
  writeShellApplication,
  coreutils,
  fleet-on,
}:
writeShellApplication {
  name = "fleet-activate";
  runtimeInputs = [
    coreutils
    fleet-on
  ];
  text = ''
    rt=$1 user=$2 system=$3 mode=$4 after=''${5:-$2}
    # As <user>, or (once the new system is active) as <then>.
    on() { fleet-on "$rt" "$user" "$1" 2>/dev/null || fleet-on "$rt" "$after" "$1"; }
    run="$system/bin/switch-to-configuration $mode"
    [ "$mode" = test ] || run="nix-env -p /nix/var/nix/profiles/system --set $system && $run"
    # The unit of an earlier activation stays loaded (to read its result): clear it first.
    fleet-on "$rt" "$user" "systemctl stop fleet-activate 2>/dev/null; systemctl reset-failed fleet-activate 2>/dev/null; \
      systemd-run --quiet --unit=fleet-activate -p Type=oneshot -p RemainAfterExit=yes --no-block \
      -p Environment=PATH=/run/current-system/sw/bin /bin/sh -c '$run'"
    sleep 10
    deadline=$(( $(date +%s) + 900 ))
    while :; do
      state=$(on 'systemctl show fleet-activate -p ActiveState --value' 2>/dev/null || true)
      case "$state" in
        active) exit 0 ;;
        failed)
          # Exit status 4: activated, but some units failed to (re)start (e.g. a busy /home that
          # cannot be remounted with new options until the next boot). The system is running;
          # the access checks that follow decide whether it is usable.
          if [ "$(on 'systemctl show fleet-activate -p ExecMainStatus --value')" = 4 ]; then
            echo "    ! activated, but some units failed to start:" >&2
            on "journalctl -u fleet-activate --no-pager -o cat | grep -E '^Failed to|failed to'" >&2 || true
            exit 0
          fi
          on 'journalctl -u fleet-activate -n 30 --no-pager' || true
          exit 1 ;;
      esac
      [ "$(date +%s)" -lt "$deadline" ] || exit 1
      sleep 5
    done
  '';
}
