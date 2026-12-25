# fleet-switch <rt> <host>: move the machine of a session into the fleet installer, keeping
# its identity. Puts the identity in /root/.fleet-carry (hostname, Tailscale state, identity
# key, Tailcat key), starts Tailcat on the current system as a second way in (fleet-provision),
# then kexecs into the installer, which restores all of it (installer/default.nix).
# Does nothing if the machine already runs the fleet installer (booted from `fleet image`).
{
  writeShellApplication,
  coreutils,
  fleet-on,
  fleet-provision,
  installer,
  targetSystem,
}:
writeShellApplication {
  name = "fleet-switch";
  runtimeInputs = [
    coreutils
    fleet-on
    fleet-provision
  ];
  text = ''
    rt=$1 host=$2
    on() { fleet-on "$rt" root "$@"; }
    put() { on "install -D -m $3 /dev/stdin '$2'" < "$1"; }

    if on 'test -e /etc/fleet-installer' 2>/dev/null; then
      echo "    ✓ already running the fleet installer" >&2; exit 0
    fi
    on 'command -v tar >/dev/null && command -v cpio >/dev/null' \
      || { echo "fleet: the machine needs tar and cpio for the switch" >&2; exit 1; }

    carry=/root/.fleet-carry
    on "rm -rf $carry && install -d -m 700 $carry && echo $host > $carry/hostname"
    on "test ! -f /var/lib/tailscale/tailscaled.state || install -m 600 /var/lib/tailscale/tailscaled.state $carry/"
    put "$rt/id/ssh_host_ed25519_key" $carry/ssh_host_ed25519_key 400
    put "$rt/id/ssh_host_ed25519_key.pub" $carry/ssh_host_ed25519_key.pub 444
    [ ! -s "$rt/id/tailscale-auth-key" ] || put "$rt/id/tailscale-auth-key" $carry/tailscale-auth-key 400
    # The Tailcat key rides along too, and serves as a second way in until the switch.
    fleet-provision "$rt" $carry/tailcat
    # The installer's sshd accepts the provisioning key (routes other than Tailscale SSH).
    on "install -d -m 700 /root/.ssh && cat >> /root/.ssh/authorized_keys" < "$rt/id/provision_key.pub"

    echo "    uploading the installer" >&2
    on 'rm -rf /root/kexec && mkdir -p /root/kexec && tar -C /root/kexec -xzf -' < ${installer}/fleet-kexec-installer-${targetSystem}.tar.gz
    boot=$(on 'cat /proc/sys/kernel/random/boot_id')
    on /root/kexec/kexec/run >/dev/null 2>&1 || true
    # Switched: it answers from another boot, as the installer. Not "it went away, then came
    # back": the installer can be back (over Tailcat) before one check notices it was gone.
    echo "    switching (it reboots into the installer)" >&2
    deadline=$(( $(date +%s) + 720 ))
    while :; do
      now=$(timeout 60 fleet-on "$rt" root 'cat /proc/sys/kernel/random/boot_id; test -e /etc/fleet-installer && echo installer' 2>/dev/null || true)
      if [ -n "$now" ] && [ "''${now%%$'\n'*}" != "$boot" ]; then
        case $now in
          *installer) break ;;
          *) echo "fleet: the machine rebooted, but not into the installer (kexec failed?). Its disk is untouched: try again." >&2; exit 1 ;;
        esac
      fi
      if [ "$(date +%s)" -ge "$deadline" ]; then
        echo "fleet: the installer did not come back. Power-cycle the machine: its disk is untouched." >&2; exit 1
      fi
      sleep 5
    done
    echo "    ✓ running the fleet installer" >&2
  '';
}
