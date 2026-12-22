# How to recover when provisioning stops

*How-to: get back into a machine after `fleet install` or `fleet adopt` stopped partway.*

Find the last stage `fleet` printed:

| Last stage | State of the machine | What to do |
| --- | --- | --- |
| Syncing, Connecting, or Switching to the fleet installer | Unchanged, apart from `/root/.fleet-carry` | Fix the cause and run the same command again |
| Recording hardware, Building | Running the fleet installer from memory. **Disk untouched** | Run `fleet install` again, or power-cycle the machine to get the old system back |
| Installing, after formatting | Disk partly written | Run `fleet install` again |
| Handing over, Rebooting, or Verifying | New system installed, provisioning Tailcat still on | Reconnect (below) and fix the access path that failed |
| Booted the installer again | The USB stick is still first in the boot order | Remove the stick, or put the internal disk first |
| Activating with `test` (adopt) | New configuration active until the next boot | Reboot to undo, or reconnect and fix |

## Reconnect

```bash
fleet connect front-desk
```
This tries the tailnet name, then the machine's derived Tailcat address. To try a route first,
add `--via tailscale:<name>`, `--via ssh:[user@]<address>` or `--via tailcat:<address>`. Use
`--user <name>` to log in as someone other than the default.

## Finish by hand

Once the access paths work, remove the provisioning access:
```bash
fleet connect front-desk
sudo systemctl stop fleet-tailcat-provision
sudo rm -rf /var/lib/fleet-provision
```
Nothing needs cleaning up on your laptop: the keys were only ever in a temporary RAM folder.

## The installer never comes back

If nothing answers on any route for several minutes after "Switching the machine to the fleet
installer", the installer did not finish booting. On a VM, look at its serial console
(`virsh console <domain>`). A power cycle brings back the old system, as long as formatting
has not started.
