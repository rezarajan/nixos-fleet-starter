# Access settings (`access.*`)

*Reference: every option that decides how a machine is reached once it is set up.*

Set fleet-wide defaults in `site.json` under `access`. Override any of them for one machine in
its `host.json` (`"access": { "ssh": { "enable": true } }`), or with `fleet set`.

## Options

| Option | Type | Default | Meaning |
| --- | --- | --- | --- |
| `access.tailscale.enable` | bool | `true` | Join the tailnet with Tailscale SSH. `fleet` has Tailscale issue its key ([below](#tailscale-keys)) |
| `access.tailscale.tags` | list | `["tag:fleet"]` | The tailnet tags of the keys `fleet` issues |
| `access.tailscale.clientId` | string | `null` | Fleet-wide. The client ID of a federated identity, to issue keys with a trusted issuer's token |
| `access.ssh.enable` | bool | `false` | Run OpenSSH: keys only (users' `sshKeys`), no passwords, no root |
| `access.ssh.lan` | bool | `false` | Also accept OpenSSH on the local network. Otherwise OpenSSH is reachable on the tailnet only |
| `access.address` | string | `null` | Where OpenSSH reaches the machine when its name alone does not: a DNS name or IPv4 address. For one machine, in its `host.json` |
| `access.tailcat.provisioning` | bool | `true` | Let `fleet` keep a Tailcat server running while it provisions the machine, on the machine's derived address. Stopped and deleted after verification |
| `access.tailcat.fallback` | bool | `false` | Keep a dormant Tailcat server that starts only when every remote path is down |
| `access.tailcat.fallbackAfter` | seconds | `600` | How long every remote path must be down before the fallback starts, and back up before it stops |
| `access.tailcat.region` | integer | `null` | The relay region inside every machine's Tailcat address (`tailcat genkey --region=list`). **Required** if either Tailcat option is on. Fixed, so addresses never change. Usually set in `site.json` |
| `access.tailcat.generation` | integer | `1` | Bump to rotate the machine's Tailcat key, and so its address |
| `identity.generation` | integer | `1` | Bump to rotate the machine's identity key. The machine must then be reinstalled or re-adopted |
| `access.tailcat.allowedClients` | list of strings | `[ ]` | Extra Tailcat client keys (`nodekey:…`) allowed to connect. `fleet` needs none: it connects with the fleet's own client key, derived from the seed |
| `access.remote` | bool, read-only | | `true` if Tailscale or OpenSSH is on. `false` means *in-person only* |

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
| sops secret `tailcat-key-<host>` | `tailcat.fallback` | The fallback server's key. `fleet sync` derives it and stores it for you, in `secrets/hosts/<host>.yaml`. Its address is the same as `fleet address <host>` |

## Tailscale keys

A machine joins the tailnet once, with an auth key. `fleet install`, `adopt` and `image` take the
first of these there is:

1. **Its own**, if you stored one: `fleet secret`, `<name>:tailscale-auth-key`
   (or `set-secret --host <name> value tailscale-auth-key`).
2. **The fleet's**, if you stored one: `set-secret value tailscale-auth-key`. Every machine can
   read it.
3. **One issued for it**, the default. Tailscale makes the key at that moment, for this machine:
   tagged, pre-approved, and good for one device and one day (a week, and more than one boot, for a
   USB stick). The machine deletes it once it has joined.

To issue keys, `fleet` needs an identity the tailnet trusts:

| Where | What |
| --- | --- |
| Your computer | An OAuth client: `set-secret value tailscale-oauth-secret`. It goes in `secrets/admin.yaml`, which only the admins can decrypt |
| Something with an identity of its own (a cloud VM, a build server) | A federated identity: your tailnet trusts its OIDC issuer, and nothing secret is stored. Set `access.tailscale.clientId` to the credential's client ID, and put a token of the issuer (audience `api.tailscale.com/<client ID>`) in `TS_ID_TOKEN` when you run `fleet` |

**Set up the OAuth client once.** In the tailnet policy, define the tag, and let yourself in to the
machines that have it:

```json
"tagOwners": { "tag:fleet": ["autogroup:admin"] },
"ssh": [{ "action": "accept", "src": ["autogroup:admin"], "dst": ["tag:fleet"], "users": ["root", "admin"] }]
```

Then, in the admin console, create an OAuth client with the scope `auth_keys` (write) and the tag
`tag:fleet`, and store its secret as above. Other tags: `access.tailscale.tags`, for the fleet, by
tag or for one machine. The client must have each of them, or a tag that owns them.

A machine you removed from the tailnet has no key left to come back with: `fleet rejoin <name>`
issues another. It needs a route that is not the tailnet (`--via`, or its Tailcat address if it
has the fallback).

To move a fleet from a stored key to issued ones, store the OAuth client, then delete
`tailscale-auth-key` with `sops secrets/common.yaml`. Machines on the tailnet stay on it.
