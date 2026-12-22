# The `fleet` command

*Reference: commands, options, routes, and what `fleet` leaves on disk.*

`fleet` is in the dev shell of your private fleet repo (`nix develop`), or run it with
`nix run .#fleet -- <command>`. Run it from the repo root, or pass `--flake <dir>`.

## Commands

Run `fleet` with no command, or with a journey (`fleet setup`, `fleet add`, `fleet usb`,
`fleet install` without a host, ...), to be guided instead: see [guided `fleet`](fleet-guided.md).
Everything below runs directly, as before.

| Command | What it does |
| --- | --- |
| `fleet install <host>` | Wipes the machine and installs `<host>`, in one command. Needs `disk.manage = true` (the default). Asks you to type the host name first, unless `--yes`. Stages below |
| `fleet adopt <host>` | Takes over an existing NixOS install and keeps its disks. Needs `disk.manage = false` and `hosts/<host>/facter.json` |
| `fleet image <host> --out <file>` | Writes a Limine USB image (UEFI and legacy BIOS) of the fleet installer with the host's identity added. See [USB stick how-to](../how-to/install-bare-metal-with-a-usb-stick.md) |
| `fleet connect <host>` | Opens a shell on the machine over whichever route answers. Logs in as the deploy user once the machine is installed, as root before that (`--user` to choose) |
| `fleet address <host>` | Prints the machine's Tailcat address. Computed offline, nothing is announced |
| `fleet bootstrap <host>` | Prints a command to paste, as root, on a machine that has a shell but no other route. It serves the host's own Tailcat address, and contains its key, so send it privately |
| `fleet sync` | Creates the fleet seed if missing, records each host's public identity, and re-encrypts secrets to it. `install`, `adopt` and `image` run it first; run it yourself only after turning on `access.tailcat.fallback` for an installed machine |

Every command needs your age key where sops looks for it: `SOPS_AGE_KEY_FILE` (sops's
standard variable) set to your key file (a plain key, or a plugin's key file with
`secrets.agePlugins` set), or sops's own default, `~/.config/sops/age/keys.txt`. sops's config
comes from Nix (`SOPS_CONFIG`).

## Options

| Option | Applies to | Meaning |
| --- | --- | --- |
| `--via <route>` | `install`, `adopt`, `connect` | A route to try first. Optional |
| `--wait <seconds>` | `install`, `adopt` | How long to wait for the machine to answer. Default 1800 |
| `--yes` | `install`, `adopt` | Skip the "type the host name" prompt |
| `--out <file>` | `image` | Where to write the USB image |
| `--user <name>` | `connect` | Log in as this user |
| `--flake <dir>` | all | The fleet repo. Default: the current directory |

## What `fleet install` does

| Stage | What happens |
| --- | --- |
| Sync | Seed, `hosts/<h>/identity.json`, re-encrypt |
| Connect | Tries `--via`, then the tailnet name `<host>`, then the host's derived Tailcat address |
| Switch | Uploads the fleet installer and switches to it with *kexec* (loading a new kernel from the running system, with no reboot). Always done, even from a stock NixOS installer. Skipped if `/etc/fleet-installer` exists, that is, the machine booted a fleet image. The machine's Tailscale state, identity key and Tailcat key are carried across |
| Record | Saves the hardware report (`hosts/<h>/facter.json`) and install facts (`install.json`: `stateVersion`, `bootLoader`) |
| Build | Builds the system and the disk script locally |
| Install | `nixos-anywhere --phases disko,install` |
| Hand over | Copies Tailscale state and the provisioning Tailcat key to the new disk, then reboots |
| Verify | Tries each enabled access path on its own. Warns if the machine booted the installer again |
| Clean up | Stops the provisioning Tailcat and deletes its key on the machine |

## Routes

Every machine is always tried at its **tailnet name**, then its **derived Tailcat address**.
`--via` adds a route to try *first*. It is optional.

| Route | Example | Use when |
| --- | --- | --- |
| `tailscale:<name>` | `tailscale:nixos` | The machine is on your tailnet under another name (for example before it is renamed to `<host>`). Tailscale SSH must let you in as root |
| `ssh:[user@]<address>[:port]` | `ssh:root@192.0.2.10` | You can reach it with plain SSH, for example on the same network |
| `tailcat:<address>` | `tailcat:tcpGFw…` | You know an address other than the derived one |

The routes are tried in order by a small helper, `fleet-connect`, which checks for a real SSH
greeting before it commits to a route.

## How the command is built

`fleet` is a small dispatcher. Each machine's commands are separate programs that Nix builds
from that machine's configuration (`lib/fleet/host.nix`), out of small single-purpose steps
(`lib/fleet/*.nix`). Whatever depends on the configuration is decided when Nix evaluates it,
not while the command runs: which access paths to set up and check, the system to install,
the options a command accepts, and whether a command applies at all.

| You type | Nix runs |
| --- | --- |
| `fleet <command> <host>` | `nix run .#legacyPackages.<system>.fleet.hosts.<host>.<command>` |
| `fleet sync` | `nix run .#legacyPackages.<system>.fleet.sync` |

`install`, `adopt` and `image` run `fleet sync` first, so the installer they build already
lets a new machine decrypt its secrets.

## Exit status

| Status | Meaning |
| --- | --- |
| `0` | Done: the machine is set up, every enabled access path was verified, and the provisioning access is removed |
| `1` | Stopped. The message says why. If the machine was already changed, the provisioning Tailcat access is **kept** so you can get in (`fleet connect <host>`) |
| `2` | Wrong arguments (usage is printed) |

## Files

| Path | In git? | What it is |
| --- | --- | --- |
| `secrets/fleet.yaml` | yes, encrypted | The fleet seed. Encrypted to the admins only, never to machines |
| `hosts/<host>/identity.json` | yes | The machine's **public** SSH key and age recipient, and the fleet's public Tailcat client key |
| `hosts/<host>/facter.json` | yes | Hardware report, recorded by `install` |
| `hosts/<host>/install.json` | yes | Install facts, recorded by `install` |

Machine keys, and the fleet's Tailcat client key, are written only to a temporary folder in RAM (`$XDG_RUNTIME_DIR`) and deleted
when the command ends.

## What `fleet` needs on the machine

- **`install`:** a root shell over the route, plus `tar` and `cpio`, and a Linux kernel with
  kexec. Any common distribution works, or a NixOS system or installer. Not needed if it booted
  a fleet USB stick.
- **`adopt`:** NixOS with `nix`, and root over the route.
