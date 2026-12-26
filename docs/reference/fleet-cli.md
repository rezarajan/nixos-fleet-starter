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
| `fleet install <host>` | Wipes the machine and installs `<host>`, in one command. Needs `disk.manage = true` (the default). Asks you to type the host name first, unless `--yes`. Run again after it was interrupted, it goes on from where the machine is. Stages below |
| `fleet adopt <host>` | Takes over an existing NixOS install and keeps its disks. Needs `disk.manage = false` and the machine's `facter.json` |
| `fleet deploy [<host>\|@<tag> ...]` | Deploys every installed machine the fleet keeps configuring, or those named (commas or spaces), several at once. A machine that cannot be reached afterwards goes back to its previous system. Sealed ones: built here and copied over. Open ones: sends the fleet's part of its `/etc/nixos` (`flake.nix`, `flake.lock`, `fleet/`), builds on the machine with its own `configuration.nix`, and switches only if that built. Refuses local machines, and an open machine whose `/etc/nixos` is a link (a clone of the repo: rebuild there) |
| `fleet status [<host>\|@<tag> ...]` | Asks each machine what it runs, and compares it with what the repo builds ([states](../how-to/day-to-day.md#see-how-the-machines-are)) |
| `fleet rejoin <host>` | Gives a machine a new Tailscale key, after you removed it from the tailnet. Reach it with `--via`, or its Tailcat address |
| `fleet hardware <host>` | Records the machine's hardware again (after you change it): runs `nixos-facter` on it and writes its `facter.json` in the repo, and on an open machine in `/etc/nixos` too. Then commit and deploy |
| `fleet fetch <host>` | An open or local machine's own files from its `/etc/nixos` (everything but the fleet's part) into its folder in the repo. Review with `git diff`, then commit. A file deleted on the machine stays in the repo |
| `fleet export <host> --out <dir>` | Writes the machine's `/etc/nixos` into `<dir>`: the fleet's part is replaced, the machine's own files are added only where `<dir>` has none. `install` does this for open and local machines |
| `fleet migrate` | Moves the machines of `hosts.json` and `hosts/<name>/` into `hosts/managed/<name>/`, sealed as they were; guided, then checked with `nix flake check` |
| `fleet image <host> --out <file>` | Writes a boot image (Limine, UEFI and legacy BIOS) of [maintenance mode](../explanation/maintenance-mode.md) with the host's identity added. `--format pxe`: a folder for iPXE instead. See [USB stick how-to](../how-to/install-bare-metal-with-a-usb-stick.md) |
| `fleet image --any --out <file>` | An image for any machine: each that starts from it waits on the tailnet as `maintenance-<id>`, to become one of the fleet's. `--system aarch64-linux` for ARM |
| `fleet machines` | The machines that wait like that, with their hardware. `--json` for programs |
| `fleet dashboard <host>` | The machine's own screen while it is in maintenance mode: network, tailnet, how far the install is, its output |
| `fleet factory` | The extensions an image can have, and the schematic of each machine's image |
| `fleet connect <host>` | Opens a shell on the machine over whichever route answers. Logs in as the deploy user once the machine is installed, as root before that (`--user` to choose) |
| `fleet address <host>` | Prints the machine's Tailcat address. Computed offline, nothing is announced |
| `fleet bootstrap <host>` | Prints a command to paste, as root, on a machine that has a shell but no other route. It serves the host's own Tailcat address, and contains its key, so send it privately |
| `fleet sync` | Creates the fleet seed if missing, records each host's public identity, and re-encrypts secrets to it. `install`, `adopt` and `image` run it first; run it yourself only after turning on `access.tailcat.fallback` for an installed machine |

Every command except `status`, `export` and the `deploy` of sealed machines needs your age key where sops looks for it: `SOPS_AGE_KEY_FILE` (sops's
standard variable) set to your key file (a plain key, or a plugin's key file with
`secrets.agePlugins` set), or sops's own default, `~/.config/sops/age/keys.txt`. sops's config
comes from Nix (`SOPS_CONFIG`).

## Options

| Option | Applies to | Meaning |
| --- | --- | --- |
| `--via <route>` | `install`, `adopt`, `connect`, `deploy` (one machine), `rejoin`, `hardware`, `fetch` | A route to try first. Optional. Deploying a sealed machine uses it instead of its name, and takes no `tailcat:` route |
| `--wait <seconds>` | `install`, `adopt`, `deploy`, `status` | How long to wait for the machine to answer. Default 1800; `deploy` 60, `status` 15 |
| `--canary <machines>` | `deploy` | Deploy these first, and stop unless all of them come out well |
| `--parallel <n>` | `deploy` | How many machines at once. Default 10 |
| `--rollback <seconds>` | `deploy` | How long a machine waits to be reached again before it goes back. Default 600; 0: never |
| `--dry-run` | `deploy` | Build everything, change nothing |
| `--batch <n>` | `deploy` | How many machines to evaluate at once. Default 10; fewer takes less memory |
| `--json`, `--fast` | `status` | Output for programs; answers only, without evaluating the fleet |
| `--yes` | `install`, `adopt` | Skip the "type the host name" prompt |
| `--out <file>` | `image` | Where to write the image |
| `--format disk\|pxe` | `image <host>` | A disk image (default), or a folder for a network boot |
| `--any`, `--system <system>` | `image` | For any machine, of that architecture |
| `--user <name>` | `connect` | Log in as this user |
| `--flake <dir>` | all | The fleet repo. Default: the current directory |

## What `fleet install` does

| Stage | What happens |
| --- | --- |
| Sync | Seed, the machine's `identity.json`, re-encrypt |
| Connect | Tries `--via`, then the tailnet name `<host>`, then the host's derived Tailcat address |
| Switch | Uploads maintenance mode and switches to it with *kexec* (loading a new kernel from the running system, with no reboot). Always done, even from a stock NixOS installer. Skipped if `/etc/fleet-installer` exists, that is, the machine booted a fleet image. The machine's Tailscale state, identity key and Tailcat key are carried across |
| Record | Saves the hardware report (`facter.json`) and install facts (`install.json`: `stateVersion`, `bootLoader`) in the machine's folder |
| Build | Builds the system and the disk script locally |
| Install | Gives the machine its plan. It then works by itself: partitions (disko), fetches what cache.nixos.org has, gets the rest from here, installs, keeps its Tailscale state and Tailcat key, and restarts. This only watches, and connects again whenever the connection is lost. An open or local machine also gets its `/etc/nixos` |
| Wait | Until its own system answers |
| Verify | Tries each enabled access path on its own. Checks that it is the same tailnet device. Says so if the machine started its image again |
| Clean up | Stops the provisioning Tailcat and deletes its key on the machine |

## Routes

Every machine is always tried at its **tailnet name**, then its `access.address` if it has one,
then its **derived Tailcat address**.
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

`fleet deploy` ends with `1` if a machine failed, came out with failed units, or was not reached
because the canary stopped the rollout. A machine that is off counts as a failure only if you
named it.

## Files

| Path | In git? | What it is |
| --- | --- | --- |
| `secrets/fleet.yaml` | yes, encrypted | The fleet seed. Encrypted to the admins only, never to machines |
| `hosts/managed/<host>/identity.json` | yes | The machine's **public** SSH key and age recipient, and the fleet's public Tailcat client key |
| `hosts/managed/<host>/facter.json` | yes | Hardware report, recorded by `install` and `hardware` |
| `hosts/managed/<host>/install.json` | yes | Install facts, recorded by `install` |

(`hosts/local/<host>/` for a local machine; `hosts/<host>/` in a repo of the first layout.)

On every machine, `sudo fleet-hardware` records its hardware again where it is built from:
`/etc/nixos/facter.json` on an open or local machine, or the machine's folder in a clone of
the repo that `/etc/nixos` links to. The previous report is kept in
`/var/lib/fleet-hardware/facter.json.previous`.

Machine keys, and the fleet's Tailcat client key, are written only to a temporary folder in RAM (`$XDG_RUNTIME_DIR`) and deleted
when the command ends.

## What `fleet` needs on the machine

- **`install`:** a root shell over the route, plus `tar` and `cpio`, and a Linux kernel with
  kexec. Any common distribution works, or a NixOS system or installer. Not needed if it booted
  a fleet USB stick.
- **`adopt`:** NixOS with `nix`, and root over the route.
