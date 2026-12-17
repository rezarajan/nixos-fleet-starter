# Access settings (`access.*`)

*Reference: every option that decides how a machine is reached once it is set up.*

Set fleet-wide defaults in `site.nix` under `access`. Override any of them for one machine in
its `hosts/<name>/default.nix` (for example `access.ssh.enable = true;`).

## Options

| Option | Type | Default | Meaning |
| --- | --- | --- | --- |
| `access.tailscale.enable` | bool | `true` | Join the tailnet with Tailscale SSH. If the machine is ever logged out, it rejoins with the `tailscale-auth-key` secret |
| `access.ssh.enable` | bool | `false` | Run OpenSSH: keys only (users' `sshKeys`), no passwords, no root |
| `access.ssh.lan` | bool | `false` | Also accept OpenSSH on the local network. Otherwise OpenSSH is reachable on the tailnet only |
| `access.tailcat.provisioning` | bool | `true` | Let `fleet` keep a Tailcat server running while it provisions the machine, on the machine's derived address. Stopped and deleted after verification |
| `access.tailcat.fallback` | bool | `false` | Keep a dormant Tailcat server that starts only when every remote path is down |
| `access.tailcat.fallbackAfter` | seconds | `600` | How long every remote path must be down before the fallback starts, and back up before it stops |
| `access.tailcat.region` | integer | `null` | The relay region inside every machine's Tailcat address (`tailcat genkey --region=list`). **Required** if either Tailcat option is on. Fixed, so addresses never change. Usually set in `site.nix` |
| `access.tailcat.generation` | integer | `1` | Bump to rotate the machine's Tailcat key, and so its address |
| `machine.identity.generation` | integer | `1` | Bump to rotate the machine's identity key. The machine must then be reinstalled or re-adopted |
| `access.tailcat.allowedClients` | list of strings | `[ ]` | Extra Tailcat client keys (`nodekey:…`) allowed to connect. `fleet` needs none: it connects with the fleet's own client key, derived from the seed |
| `access.remote` | bool, read-only | | `true` if Tailscale or OpenSSH is on. `false` means *in-person only* |
| `access.deployUser` | string, read-only | `site.deployUser` | The account `fleet` and Colmena log in as |

## End states

| Tailscale | OpenSSH | Result |
| --- | --- | --- |
| on | off | Reached over the tailnet (Tailscale SSH). The usual setup |
| on | on | Tailscale SSH, plus OpenSSH for tools that need a real sshd |
| off | on, `lan = true` | OpenSSH on the local network only |
| off | off | **In-person only.** Nothing listens for remote logins |

## Rules the build enforces

The build stops with a message if:

- OpenSSH is tailnet-only (`lan = false`) but Tailscale is off: nothing could reach it.
- `tailcat.fallback` is on but the machine's identity is not recorded yet (`fleet sync`).
- A Tailcat option is on but `access.tailcat.region` is not set.
- `fallback` is on for an in-person-only machine: there is no remote path to back up.
- `fallback` is on but no admin user has `sshKeys`: nobody could log in through it.
- The machine is in-person only and no admin has `password = true`: nobody could log in at all.
- The deploy user is not an admin with an SSH key, on a machine with remote access.

## Files and services on the machine

| Path or unit | Present when | Purpose |
| --- | --- | --- |
| `fleet-tailcat-provision.service` | `tailcat.provisioning` | Serves the provisioning key. Starts only while `/var/lib/fleet-provision/tailcat/server.private.json` exists |
| `/var/lib/fleet-provision/` | during provisioning only | Tailcat key, allow list, SSH key. Deleted by `fleet` after verification |
| `fleet-tailcat-fallback.service` | `tailcat.fallback` | The dormant break-glass server. Started only by the watchdog |
| `fleet-access-watchdog.timer` | `tailcat.fallback` | Checks every minute whether every remote path is down |
| sops secret `tailcat-key-<host>` | `tailcat.fallback` | The fallback server's key. `fleet sync` derives it and stores it for you. Its address is the same as `fleet address <host>` |
