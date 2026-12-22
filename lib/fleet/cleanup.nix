# fleet-cleanup <rt> <user>: stop the provisioning Tailcat server on the machine and delete
# its key, then check that over a path other than Tailcat (when there is one).
# The removal runs detached, because this connection may itself go through that server.
{
  writeShellApplication,
  coreutils,
  gnused,
  fleet-on,
}:
writeShellApplication {
  name = "fleet-cleanup";
  runtimeInputs = [
    coreutils
    gnused
    fleet-on
  ];
  text = ''
    rt=$1 user=$2
    fleet-on "$rt" "$user" "systemd-run --quiet --on-active=5 -p Environment=PATH=/run/current-system/sw/bin \
      /bin/sh -c 'systemctl stop fleet-tailcat-provision; systemctl stop fleet-tailcat-provision-pre; \
                  rm -rf /var/lib/fleet-provision /root/.fleet-carry'"
    sed -i '/^tailcat /d' "$rt/conn/routes"
    sleep 15
    rc=255 # what ssh exits with when no route answers (none left: in person only)
    if [ -s "$rt/conn/routes" ]; then
      rc=0
      fleet-on "$rt" "$user" 'test ! -e /var/lib/fleet-provision && ! systemctl -q is-active fleet-tailcat-provision fleet-tailcat-provision-pre' || rc=$?
    fi
    if [ "$rc" = 0 ]; then
      echo "    ✓ provisioning Tailcat stopped and its key deleted" >&2
    elif [ "$rc" = 255 ]; then
      echo "    ✓ removal scheduled (no other route from here to check it with)" >&2
    else
      echo "fleet: provisioning access is still on the machine. Remove it by hand:" >&2
      echo "  sudo systemctl stop fleet-tailcat-provision; sudo rm -rf /var/lib/fleet-provision" >&2
      exit 1
    fi
  '';
}
