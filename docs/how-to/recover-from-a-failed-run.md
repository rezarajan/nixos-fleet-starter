# How to recover when provisioning stops

*How-to: get back into a machine after `fleet install` or `fleet adopt` stopped partway.*

Find the last stage `fleet` printed:

| Last stage | State of the machine | What to do |
| --- | --- | --- |
| Syncing, Connecting, or Putting it into maintenance mode | Unchanged, apart from `/root/.fleet-carry` | Fix the cause and run the same command again |
| Recording hardware, Building | In maintenance mode, in memory. **Disk untouched** | Run `fleet install` again, or power-cycle the machine to get the old system back |
| Installing, "the connection was lost" | The machine goes on by itself as far as it can | Nothing: `fleet` connects again. If it gave up, or you stopped it: run `fleet install` again, from any computer. It says "its install has begun already" and does what is left |
| Installing, "the install of ... stopped" | In maintenance mode, disk partly written | The reason is above that line, and on the machine's screen. Fix it and run `fleet install` again: it goes on from there |
| Installing, and the power went | Disk partly written, memory lost | Start it from its image again (or from its old system, if formatting had not begun) and run `fleet install`: what is on the disk already is kept |
| Waiting for its own system, or Verifying | New system installed, provisioning Tailcat still on | Reconnect (below) and fix the access path that failed |
| It started the installer image again | Its screen says `IS INSTALLED ALREADY`; nothing was changed | Remove the image, or put the internal disk first |
| Activating with `test` (adopt) | New configuration active until the next boot | Reboot to undo, or reconnect and fix |

## See what the machine is doing

`fleet dashboard front-desk` shows the machine's own screen, in your terminal: its network, its
tailnet address, how far the install is, and its output. The same is on its monitor, and in short
on its serial console.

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

## Maintenance mode never comes up

If nothing answers on any route for several minutes after "Putting front-desk into maintenance
mode", it did not finish booting. On a VM, look at its serial console
(`virsh console <domain>`). A power cycle brings back the old system, as long as formatting
has not started.
