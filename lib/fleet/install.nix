# fleet-install <rt> <host> <deploy-user> <plan.json> <system> <wait>: have the machine of this session,
# in maintenance mode, install its own system, and watch.
#
# The machine does the work (installer/agent/install.go): it gets a plan, and from then on this
# only shows its output, and sends the store paths that no binary cache has. So a connection that
# drops costs nothing: this connects again, asks how far it is, and goes on from there. If it
# cannot, the machine still goes on, and `fleet install <host>` later takes it up again.
#
# <plan.json> is what Nix knows (host.nix); the list of store paths is added here. Files for the
# new system are in <rt>/extra, the disk passphrase, if it needs one, in <rt>/disk-passphrase.
{
  writeShellApplication,
  coreutils,
  gnutar,
  jq,
  nix,
  fleet-on,
  fleet-probe,
}:
writeShellApplication {
  name = "fleet-install";
  runtimeInputs = [
    coreutils
    gnutar
    jq
    nix
    fleet-on
    fleet-probe
  ];
  text = ''
    rt=$1 host=$2 deploy=$3 plan=$4 system=$5 wait=$6
    on() { fleet-on "$rt" root "$@"; }
    export PATH="$rt/conn/bin:$PATH" # nix's ssh is the session's
    log=$rt/log
    : >"$log"

    # Each store path, its size, and whether the machine can fetch it: signed by cache.nixos.org.
    nix path-info --recursive --json --json-format 1 "$system" | jq --slurpfile p "$plan" '
      $p[0] + {closure: [to_entries[] | {path: .key, size: .value.narSize,
        cached: any(.value.signatures[]?; startswith("cache.nixos.org-1:"))}]}' >"$rt/plan.json"

    # What was confirmed (host.nix) holds for this boot of the machine only: should it start again,
    # nothing on its disk is erased without asking once more.
    word() {
      [ -e "$rt/confirmed" ] || return 0
      local boot
      boot=$(on 'cat /proc/sys/kernel/random/boot_id') || return 1
      jq --arg b "$boot" '.erase = $b' "$rt/plan.json" >"$rt/plan.new" && mv "$rt/plan.new" "$rt/plan.json" && rm "$rt/confirmed"
    }

    # Hand it over. Every part can be done again: what is there already is left alone.
    start() {
      local tools
      word || return 1
      # Into the memory: the scripts that partition and mount. It fetches what it can by itself.
      mapfile -t tools < <(jq -r '.disko, .mount' "$rt/plan.json")
      nix copy --no-check-sigs --substitute-on-destination --to ssh-ng://root@fleet-target "''${tools[@]}" || return 1
      # An install that is already on its way has these, and maybe a key that this run has not.
      if [ "$(jq -r '.install.host // ""' "$rt/status.json")" != "$host" ] || ! on "test -d /run/fleet-install/extra-$host"; then
        tar -C "$rt/extra" --owner=0 --group=0 -c . | on "umask 077; mkdir -p /run/fleet-install && cd /run/fleet-install && rm -rf new-$host && mkdir new-$host && tar -C new-$host -xp && rm -rf extra-$host && mv new-$host extra-$host" || return 1
      fi
      if [ -s "$rt/disk-passphrase" ]; then
        on 'umask 077; cat >/tmp/luks-passphrase' <"$rt/disk-passphrase" || return 1
      fi
      on 'fleet-maintenance begin' <"$rt/plan.json" >/dev/null
    }

    # state: what the machine is doing now, after it was out of reach.
    state() { fleet-probe "$rt" "$host" "$deploy" "$wait"; }
    lost() {
      echo "fleet: $host cannot be reached any more. What it had started goes on without this computer." >&2
      echo "  Run this again to see how far it is and to finish: fleet install $host" >&2
      exit 1
    }
    begun=0 failures=0 unsent=0 sent=
    while :; do
      if [ "$begun" = 0 ]; then
        rc=0; start || rc=$?
        if [ "$rc" = 0 ]; then begun=1 failures=0
        else
          failures=$((failures + 1))
          [ "$failures" -lt 5 ] || { echo "fleet: the install could not be started; the reason is above" >&2; exit 1; }
          echo "    ! that did not get through: again" >&2
          now=$(state) || lost
          case $now in installed | spent) exit 0 ;; esac # `finish` sees which
          continue
        fi
      fi
      set +e
      on "fleet-maintenance follow $(stat -c %s "$log") $host" 2>"$rt/why" | tee -a "$log" >&2
      rc=''${PIPESTATUS[0]}
      set -e
      case $rc in
        0) exit 0 ;; # it restarts now
        10)
          # What no cache has. Into the new system's own store, on its disk.
          nix copy --no-check-sigs --to 'ssh-ng://root@fleet-target?remote-store=local%3Froot=%2Fmnt' "$system" || {
            # Again, unless it gets no further: a full disk, say, does not get better.
            now=$(on "fleet-maintenance status" 2>/dev/null | jq -r '.paths // empty' || true)
            if [ -n "$now" ]; then
              if [ "$now" = "$sent" ]; then unsent=$((unsent + 1)); else unsent=0 sent=$now; fi
              [ "$unsent" -lt 5 ] || { echo "fleet: the rest of the system cannot be sent; the reason is above. Fix it and run fleet install $host again: it goes on from there" >&2; exit 1; }
            fi
            sleep 3
          }
          ;;
        11)
          echo "fleet: the install of $host stopped; the reason is above. The machine is still in maintenance mode: fix it and run fleet install $host again, it goes on from there" >&2
          exit 1
          ;;
        12) begun=0; : >"$log" ;; # it was restarted, and knows nothing of an install
        *)
          # Its own error is no lost connection. But 127 is: no such program, as what answers now is
          # the installed system.
          [ "$rc" = 255 ] || [ "$rc" = 127 ] || { cat "$rt/why" >&2; exit 1; }
          if grep -q '^==> \[[456]/' "$log"; then echo "    - the connection has ended: the machine finishes by itself, and restarts" >&2
          else echo "    - the connection was lost; the install goes on on the machine. Connecting again" >&2; fi
          now=$(state) || lost
          case $now in
            installed) exit 0 ;;
            installing) echo "    ✓ connected again" >&2 ;;
            # It was finished, and has started its image again.
            spent) exit 0 ;;
            waiting) begun=0; : >"$log" ;;
            *) lost ;;
          esac
          ;;
      esac
    done
  '';
}
