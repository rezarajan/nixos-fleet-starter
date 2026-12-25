# fleet-handover <rt> <keep-tailscale:0|1> <provisioning:0|1>: just before the installer
# reboots into the new system (mounted at /mnt), give it what keeps it reachable the same way:
#   keep-tailscale  the installer's Tailscale state: the same tailnet device, no new login.
#                   0: Tailscale is off in the end state, so the device is logged out instead.
#   provisioning    the Tailcat key, so the new system serves the same address until
#                   `fleet` has verified access (modules/access.nix, fleet-tailcat-provision).
# Then reboots.
{ writeShellApplication, fleet-on }:
writeShellApplication {
  name = "fleet-handover";
  runtimeInputs = [ fleet-on ];
  text = ''
    rt=$1 keepTailscale=$2 provisioning=$3
    on() { fleet-on "$rt" root "$@"; }
    put() { on "install -D -m $3 /dev/stdin '$2'" < "$1"; }
    detach='systemd-run --quiet -p Environment=PATH=/run/current-system/sw/bin'

    if [ "$keepTailscale" = 1 ] && on 'test -f /var/lib/tailscale/tailscaled.state'; then
      on 'install -d -m 700 /mnt/var/lib/tailscale && cp -a /var/lib/tailscale/. /mnt/var/lib/tailscale/'
      echo "    ✓ Tailscale state handed over: the same tailnet device" >&2
    fi
    # In case the installer never joined the tailnet: the new system does, with the same key.
    if [ "$keepTailscale" = 1 ] && [ -s "$rt/id/tailscale-auth-key" ]; then
      put "$rt/id/tailscale-auth-key" /mnt/var/lib/fleet-tailscale/auth-key 400
    fi
    if [ "$provisioning" = 1 ] && [ -s "$rt/address" ]; then
      for f in server.private.json allow authorized_keys; do
        put "$rt/id/tailcat/$f" "/mnt/var/lib/fleet-provision/tailcat/$f" 400
      done
      echo "    ✓ Tailcat key handed over: the same address after the reboot" >&2
    fi
    if [ "$keepTailscale" = 1 ]; then
      on "$detach --on-active=2 systemctl reboot"
    else
      on "$detach --on-active=2 /bin/sh -c 'tailscale logout; systemctl reboot'"
    fi
    echo "    rebooting" >&2
  '';
}
