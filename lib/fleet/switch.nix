# fleet-switch <rt> <flake> <host> <wifi>: move the machine of a session into maintenance mode,
# keeping who it is: its identity (carry.nix) and its Tailscale state go along. Starts Tailcat on
# the current system first, as a second way in (fleet-provision), then loads maintenance mode's
# kernel over the running one (installer/kexec-run.sh).
#
# A machine that is in maintenance mode already stays as it is. If it booted an image that is for
# any machine, it gets this one's Tailcat address.
{
  writeShellApplication,
  coreutils,
  gnutar,
  fleet-on,
  fleet-wait,
  fleet-provision,
  fleet-carry,
  installer,
  targetSystem,
}:
writeShellApplication {
  name = "fleet-switch";
  runtimeInputs = [
    coreutils
    gnutar
    fleet-on
    fleet-wait
    fleet-provision
    fleet-carry
  ];
  text = ''
    rt=$1 flake=$2 host=$3 wifi=$4
    on() { fleet-on "$rt" root "$@"; }

    # 2: this release's maintenance mode. An older one is switched over like any other system.
    if [ "$(on 'cat /etc/fleet-installer 2>/dev/null' || true)" = 2 ]; then
      # Started from an image that is for any machine: from now on it is this one.
      if ! on "grep -qF '$(cut -d' ' -f2 "$rt/id/provision_key.pub")' /var/lib/fleet-carry/ssh/authorized_keys"; then
        on 'cat >>/var/lib/fleet-carry/ssh/authorized_keys' <"$rt/id/provision_key.pub"
        if [ -s "$rt/address" ]; then
          mkdir -p "$rt/assign"
          cp "$rt/id/tailcat/server.private.json" "$rt/id/tailcat/allow" "$rt/address" "$rt/assign/"
          tar -C "$rt/assign" --owner=0 --group=0 -c . | on 'umask 077
            mkdir -p /var/lib/fleet-carry/tailcat && tar -C /var/lib/fleet-carry/tailcat -x && systemctl start fleet-tailcat-provision.service'
        fi
      fi
      echo "    ✓ in maintenance mode already" >&2; exit 0
    fi
    on 'command -v tar >/dev/null && command -v gzip >/dev/null' \
      || { echo "fleet: the machine needs tar and gzip for the switch" >&2; exit 1; }

    # The Tailcat key serves as a second way in until the switch.
    fleet-provision "$rt" /root/.fleet-carry/tailcat
    echo "    uploading maintenance mode ($(( $(stat -Lc %s ${installer}/fleet-maintenance-${targetSystem}.tar.gz) / 1000000 )) MB)" >&2
    try=1
    until on 'rm -rf /root/kexec && mkdir -m 700 /root/kexec && tar -C /root/kexec --strip-components=1 -xzf -' <${installer}/fleet-maintenance-${targetSystem}.tar.gz; do
      [ "$try" -lt 5 ] || { echo "fleet: the upload failed five times" >&2; exit 1; }
      try=$((try + 1))
      echo "    ! the upload broke off: again ($try of 5)" >&2
      fleet-wait "$rt" root up 600
    done
    fleet-carry "$rt" "$flake" "$host" "$wifi" "$rt/carry"
    tar -C "$rt/carry" --owner=0 --group=0 -c . | on 'umask 077; mkdir -p /root/kexec/carry && tar -C /root/kexec/carry -x
      if [ -f /var/lib/tailscale/tailscaled.state ]; then cp /var/lib/tailscale/tailscaled.state /root/kexec/carry/; fi'

    boot=$(on 'cat /proc/sys/kernel/random/boot_id')
    out=$(on /root/kexec/run 2>&1) || {
      rc=$?
      # The connection may end before its answer does: only a real answer is a failure.
      [ "$rc" = 255 ] || { echo "$out" >&2; echo "fleet: the machine could not switch. Its disk is untouched." >&2; exit 1; }
    }
    # Switched: it answers from another boot, in maintenance mode. Not "it went away, then came
    # back": it can be back (over Tailcat) before one check notices it was gone.
    echo "    switching" >&2
    deadline=$(( $(date +%s) + 720 ))
    while :; do
      now=$(timeout 60 fleet-on "$rt" root 'cat /proc/sys/kernel/random/boot_id; test -e /etc/fleet-installer && echo installer' 2>/dev/null || true)
      if [ -n "$now" ] && [ "''${now%%$'\n'*}" != "$boot" ]; then
        case $now in
          *installer) break ;;
          *) echo "fleet: the machine restarted, but not into maintenance mode (kexec failed?). Its disk is untouched: try again." >&2; exit 1 ;;
        esac
      fi
      if [ "$(date +%s)" -ge "$deadline" ]; then
        echo "fleet: maintenance mode did not come up. Power-cycle the machine: its disk is untouched." >&2; exit 1
      fi
      sleep 3
    done
    echo "    ✓ in maintenance mode" >&2
  '';
}
