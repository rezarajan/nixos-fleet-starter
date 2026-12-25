# fleet-activate <rt> <user> <system> test|switch [<then>] [<rollback>]: activate a system on the
# machine, detached from this connection, and wait for the result. Detached, because restarting
# tailscaled would otherwise kill the Tailscale SSH session running the activation, halfway through.
# `test` changes nothing permanent (a reboot undoes it); `switch` also makes it the default.
# Units that fail to (re)start are reported, not fatal (switch-to-configuration exit 4): <rt>/degraded
# then says so to the caller.
# <then>: who can still log in once the new system is active, if <user> may no longer (the
# new system turns root's OpenSSH login off, for one): its result is read as either.
# <rollback>: seconds the machine waits to hear from here again, on a new connection, before it
# goes back by itself to the system it ran (0, the default: never). It counts down on the
# machine, so a system that cuts it off from the network is undone too.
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
    rt=$1 user=$2 system=$3 mode=$4 after=''${5:-$2} rollback=''${6:-0}
    rm -f "$rt/degraded"
    # As <user>, or (once the new system is active) as <then>.
    on() { fleet-on "$rt" "$user" "$1" 2>/dev/null || fleet-on "$rt" "$after" "$1"; }

    fleet-on "$rt" "$user" "sh -s -- $system $mode $rollback" <<'EOF'
    set -eu
    system=$1 mode=$2 rollback=$3 profile=/nix/var/nix/profiles/system
    # Units of an earlier activation stay loaded (to read its result): clear them first.
    # One at a time, as systemctl stops none of them when one is not loaded.
    for unit in fleet-rollback.timer fleet-rollback.service fleet-activate.service; do
      systemctl stop $unit 2>/dev/null || true
      systemctl reset-failed $unit 2>/dev/null || true
    done
    detached="systemd-run --quiet -p Type=oneshot -p Environment=PATH=/run/current-system/sw/bin"
    if [ "$rollback" -gt 0 ]; then
      prev=$(readlink -f /run/current-system)
      $detached --unit=fleet-rollback -p SuccessExitStatus=4 --on-active="$rollback" --timer-property=AccuracySec=1s /bin/sh -c \
        "systemctl stop fleet-activate.service; nix-env -p $profile --set $prev; $prev/bin/switch-to-configuration switch"
    fi
    run="$system/bin/switch-to-configuration $mode"
    [ "$mode" = test ] || run="nix-env -p $profile --set $system && $run"
    $detached --unit=fleet-activate -p RemainAfterExit=yes --no-block /bin/sh -c "$run"
    EOF

    # Reached again, on a new connection: the machine need not go back. True only if it is
    # still on the new system (it may have gone back a moment ago).
    confirm() {
      [ "$rollback" -gt 0 ] || return 0
      on "systemctl stop fleet-rollback.timer; ! systemctl -q is-active fleet-rollback.service && test \"\$(readlink -f /run/current-system)\" = $system"
    }
    sleep 3
    if [ "$rollback" -gt 0 ]; then limit=$((rollback + 300)); else limit=900; fi
    deadline=$(( $(date +%s) + limit ))
    while :; do
      state=$(on 'systemctl show fleet-activate -p ActiveState --value' 2>/dev/null || true)
      case "$state" in
        active)
          confirm && exit 0
          echo "    ! it answered too late, and went back to the system it ran before" >&2
          exit 1 ;;
        failed)
          # Exit status 4: activated, but some units failed to (re)start (e.g. a busy /home that
          # cannot be remounted with new options until the next boot). The system is running;
          # the access checks that follow decide whether it is usable.
          if [ "$(on 'systemctl show fleet-activate -p ExecMainStatus --value')" = 4 ] && confirm; then
            echo "    ! activated, but some units failed to start:" >&2
            on "journalctl -u fleet-activate --no-pager -o cat | grep -E '^Failed to|failed to'" >&2 || true
            on "systemctl reset-failed fleet-activate.service" 2>/dev/null || true # fleet status names the units themselves
            touch "$rt/degraded"
            exit 0
          fi
          on 'journalctl -u fleet-activate -n 30 --no-pager' >&2 || true
          if [ "$rollback" -gt 0 ]; then
            echo "    ! activation failed: going back to the system it ran before" >&2
            # In this order: stopping the timer first would unload the service it is for.
            on 'systemctl start --no-block fleet-rollback.service; systemctl stop fleet-rollback.timer' >&2 || true
          fi
          exit 1 ;;
        inactive)
          # The rollback stopped it: the machine is back on its earlier system.
          if [ "$rollback" -gt 0 ]; then
            echo "    ! the new system could not be reached: the machine went back to the one it ran before" >&2
            exit 1
          fi ;;
      esac
      if [ "$(date +%s)" -ge "$deadline" ]; then
        echo "    ! no answer since the activation''${state:+ (it is $state)}" >&2
        exit 1
      fi
      sleep 3
    done
  '';
}
