# NixOS Fleet Starter

**Your office's workstations, declared in one repo, installed and managed from anywhere.**

KDE Plasma desktops on NixOS, set up and updated entirely over the network. Nobody needs to be at
the machine, and you don't need to be on its network. Describe your machines and people in a
small private repo, and one command does the rest.

```bash
fleet image front-desk --out front-desk.img   # a USB stick for a brand-new PC
fleet install front-desk                       # from anywhere: wipe, install, verify
colmena apply                                  # later: update every machine
```

This repo holds the machinery (installer, `fleet` command, desktop setup) and a starting point
for your own fleet repo. **Your fleet lives in a private repo** made from it; it holds no real
machines, keys or secrets itself. You get updates with `nix flake update`, checked by
`nix flake check`, and your repo never has to change for one.

| | |
| --- | --- |
| **Desktop** | NixOS 26.11 · KDE Plasma 6 (Wayland) · Chrome · office suite (pdfcraft, wordcraft, gridcraft) · OBS · Ghostty |
| **Reach** | Tailscale, with [Tailcat](https://tailscale.com/blog/tailcat) as a second way in while provisioning. Per machine: Tailscale, OpenSSH, or in-person only |
| **Install** | One command, over the network. Bare metal from a USB stick, or any running Linux. `fleet adopt` takes over a NixOS install and keeps its disk |
| **Identity** | Every machine's keys derived from one fleet seed: nothing per machine to store or copy |
| **Disks** | btrfs, hourly snapshots of `/` and `/home`, optional encryption. Limine boot loader by default (systemd-boot or GRUB selectable); UEFI or legacy BIOS |
| **Hardware** | Detected per machine: drivers, firmware, GPUs (incl. Nvidia), VM guest tools, 3D in VMs |
| **People** | Defined once, the same on every machine. Passwords stored encrypted |

---

## Quick start

### Before you start

- **Nix** with flakes enabled.
- A **[Tailscale](https://tailscale.com) tailnet**, and in its access policy an `ssh` rule
  that lets you in to your machines' tag as `root` and `admin` with `"action": "accept"`.
- **A private repo for your fleet.** Its names, keys and (encrypted) secrets belong there,
  not in public.

### 1. Make your fleet repo

```bash
nix flake new -t github:rezarajan/nixos-fleet-starter my-fleet
cd my-fleet && nix run          # the guided fleet: pick init, then setup
```

`init` starts git or jj: Nix only sees files that version control knows about. This matters
most when `my-fleet` sits inside another git repo: Nix then looks at that repo instead, and
fails. `setup` stops if you skip it.

After that, `nix run` in the repo is `fleet`: with no command it is the menu, and
`nix run . -- install front-desk` runs any command below. `nix develop` gives a shell with
`fleet`, `set-secret`, `colmena`, `sops` and `tailcat`. Guided `fleet` is an app in your
terminal: the journeys beside a dashboard of the fleet, a journey's questions (secrets too,
never saved) on one form where shift+tab goes back to any of them, a review of every step
before anything runs, and each step's progress as it runs, phase by phase. It remembers where
you stopped, and runs each step with Nix-store programs only. `--yes` gives plain output for
scripts. See [guided `fleet`](docs/reference/fleet-guided.md).

You get:

```
flake.nix                    imports this repo as `fleet`; never needs editing
site.json                     your fleet: time zone, admins, how machines are reached, people
hosts.json                    your machines: one line each
hosts/                       what `fleet` records about each machine (hardware, install facts)
secrets/                     encrypted secrets (`set-secret` writes them)
secrets/common.yaml.example  what the secrets look like, unencrypted
```

Everything secret is encrypted with [sops](https://github.com/getsops/sops). Its config is
built by Nix and handed to sops through `SOPS_CONFIG`, so there is no `.sops.yaml` to keep.

Bring your own age key: a plain one (`age-keygen -o <path>`), or one on a TPM, YubiKey,
Ledger or other device through its age plugin. Point sops's standard variable at its key file:
```bash
export SOPS_AGE_KEY_FILE=<path-to-your-age-key-file>
```
For a hardware key, also name its plugin in `site.json` (`"secrets": { "agePlugins": [ "yubikey" ] }`).
That is the only change: Nix puts the plugin wherever sops runs.

### 2. Describe your fleet

`fleet setup` asks for all of this and writes `site.json`. Later changes: `fleet set` (every setting, with the valid values to pick from), `fleet user-add`, `fleet wifi-add`, and their `-remove` twins. The table is what the file holds.

| Set | How to get it |
| --- | --- |
| `timeZone` | e.g. `"Europe/London"` |
| `secrets.admins` | your age recipient (`age1...`): `age-keygen -y "$SOPS_AGE_KEY_FILE"`, or the one your plugin printed |
| `secrets.agePlugins` | only for a hardware key: its plugin, e.g. `[ "yubikey" ]` or `[ "tpm" ]` |
| `users.admin.sshKeys` | your SSH public key (`~/.ssh/id_ed25519.pub`) |
| `access.tailcat.region` | a relay region near your machines: `tailcat genkey --region=list` |
| `wifi` | only for machines without a network cable: `"office": { "ssid": "Office Wi-Fi" }` |
| `users` | one entry per person |

### 3. Create the secrets

```bash
set-secret value tailscale-auth-key         # Tailscale admin > Settings > Keys: reusable, pre-approved, tagged
set-secret password alice                   # once per person who logs in with a password
set-secret value wifi-office                # once per Wi-Fi network in site.json, if any (or: fleet secret)
```

### 4. Add a machine

```bash
fleet add            # asks the name and whether to encrypt its disk
fleet set            # anything else: pick the machine, the setting, then a valid value
```
It is one entry in `hosts.json` (`"front-desk": {}` means the fleet defaults). A machine's CPU
architecture is listed for both x86_64 and aarch64 in `nix flake show` until you set its
`system`.

### 5. Install it

**A brand-new PC (bare metal):**
```bash
fleet image front-desk --out front-desk.img
sudo dd if=front-desk.img of=/dev/sdX bs=4M conv=fsync status=progress
```
At the PC: turn Secure Boot off, plug in the stick and a network cable (or be in range of a
Wi-Fi network from `site.json`), and boot the stick once. It appears on your tailnet as
`front-desk`. Then, from anywhere:
```bash
fleet install front-desk
```

**A PC that already runs Linux and is on your tailnet:**
```bash
fleet install front-desk --via tailscale:its-current-name
```

`fleet` creates the fleet seed the first time, records the PC's
hardware, picks its disk, installs, checks that you can still get in, and only then removes
the temporary access it used. Commit what it recorded in `hosts/` and `secrets/`.

### 6. Day to day

```bash
colmena apply                      # deploy changes to every installed machine
fleet update                       # update everything, check it, then deploy
fleet connect front-desk           # a shell on a machine
```

## Two ways to work: Nix, or guided

The guided `fleet` is a front end, not a second system. Every journey runs the commands below,
on the same files (`site.json`, `hosts.json`, `hosts/`, `secrets/`), so you can switch between
the two at any time. [`scripts/journeys.txt`](scripts/journeys.txt) shows each journey's commands.

| Task | With Nix | Guided |
| --- | --- | --- |
| Change a setting | edit `site.json` or `hosts.json` (or `hosts/<name>/default.nix`, a NixOS module) | `fleet set` |
| Check the fleet | `nix flake check` | (part of `fleet update`) |
| Update the template | `nix flake update && nix flake check` | `fleet update` |
| Deploy | `colmena apply`, or `nixos-rebuild switch --flake .#<host> --target-host admin@<host> --sudo` | `fleet deploy` |
| Build a machine | `nix build .#<host>` | |
| Secrets | `set-secret value <name>`, `set-secret password <user>` | `fleet secret` |
| Install, adopt | `fleet install <host>`, `fleet adopt <host>` | `fleet install`, `fleet usb`, `fleet reach`, `fleet adopt` |

`nix flake check` in your fleet repo evaluates every installed machine to its full system
(nothing is built, so it takes seconds), and every machine's settings: a misspelled setting or
a wrong value fails it, naming the file. A machine you have added but not installed yet has
its `fleet` commands, but no system yet: it shows up in `nixosConfigurations`, `packages` and
`colmena apply` once its hardware is recorded (`hosts/<name>/facter.json`).

For everything the settings cannot say, pass NixOS modules to every machine in `flake.nix`
(`fleet.lib.mkFleet { root = ./.; modules = [ ./common.nix ]; }`), or to one machine in
`hosts/<name>/default.nix`. To choose your own nixpkgs, add a `nixpkgs` input and
`inputs.fleet.inputs.nixpkgs.follows = "nixpkgs";`. Until you do, the template picks it
(a release branch, `nixos-26.11` now).

## How a remote install keeps its connection

Reinstalling a machine you can only reach over the network replaces its operating system
twice (current system, then an installer that runs from memory, then the new system) while
you stay connected. `fleet` makes the machine keep **the same tailnet identity and the same
Tailcat address** through every stage, so the connection always finds it again.

The keys behind that identity are not stored per machine. They are **derived** from one
secret, the fleet seed, plus the machine's name. Spare access is removed only after your
real access is verified.

```mermaid
sequenceDiagram
    autonumber
    actor You as You (fleet)
    participant Net as Tailnet / Tailcat
    participant Box as The machine
    participant Inst as Fleet installer (in RAM)

    Note over You: fleet install derives the host's keys from the fleet seed.<br/>They live in a RAM folder for this one command.
    alt Bare metal
        You->>Box: fleet image writes a USB stick, someone boots the machine from it
        Box->>Net: comes up as the host name and on its derived Tailcat address
    else Machine already reachable
        You->>Box: --via route, or its tailnet name, or its derived Tailcat address
    end
    You->>Net: connect (tailnet name first, then Tailcat address)
    alt Booted from the stick
        Note over Box,Inst: already the fleet installer, no switch needed
    else Any other system
        You->>Box: carry identity over: Tailscale state, identity key, Tailcat key
        You->>Box: switch to the fleet installer with kexec
        Box--xNet: old system gone
        Inst->>Net: back as the SAME tailnet device and the SAME Tailcat address
    end
    You->>Inst: record hardware (hosts/host/facter.json) and install facts (install.json)
    You->>Inst: build, then partition (disko) and install (nixos-anywhere)
    You->>Inst: hand over Tailscale state and the Tailcat key to the new disk
    Inst->>Inst: reboot
    Box->>Net: new system, same tailnet device, same Tailcat address
    You->>Box: verify each access path on its own
    alt all verified
        You->>Box: remove the provisioning Tailcat key
        You->>You: delete the RAM folder
    else something failed
        Note over You,Box: Tailcat stays up so you can fix it
    end
```

The full version, with the reasons behind each step: [How remote provisioning keeps its
connection](docs/explanation/remote-provisioning.md).

> **Status:** tested end to end on virtual machines: remote install, adopt, and a blank
> machine booted from a `fleet image` stick, reached over Tailscale; on one VM, a fresh
> install over OpenSSH, a reinstall over Tailcat alone, a `fleet image` stick installed over
> Tailcat, the fallback watchdog (break-glass Tailcat started when every path was down, and
> stopped when one came back), and `fleet adopt` over OpenSSH, including its reboot-to-undo;
> then `nix flake check`, `colmena build` and `nixos-rebuild --target-host`. Real hardware is
> still to test.

## Documentation

| | |
| --- | --- |
| **Tutorial**: learn by doing | [Your first fleet: one VM, installed over Tailscale](docs/tutorials/your-first-fleet.md) |
| **How-to guides**: get a task done | [Add a machine](docs/how-to/add-a-machine.md) · [Install a machine remotely](docs/how-to/install-a-machine.md) · [Install bare metal with a USB stick](docs/how-to/install-bare-metal-with-a-usb-stick.md) · [Adopt an existing NixOS install](docs/how-to/adopt-a-machine.md) · [Reach a machine not on your tailnet](docs/how-to/reach-a-machine-not-on-your-tailnet.md) · [Recover when provisioning stops](docs/how-to/recover-from-a-failed-run.md) · [Day to day](docs/how-to/day-to-day.md) |
| **Reference**: look something up | [The `fleet` command](docs/reference/fleet-cli.md) · [Guided `fleet`](docs/reference/fleet-guided.md) · [Access settings](docs/reference/access.md) · [Your fleet repo and its settings](docs/reference/fleet-repo.md) |
| **Explanation**: understand why | [How remote provisioning keeps its connection](docs/explanation/remote-provisioning.md) · [Security model](docs/explanation/security.md) |

## Things to know

- **Snapshots are not backups.** They live on the same disk: they cover accidental deletes, not a dead disk.
- **Nvidia:** RTX 20 / GTX 16 and newer get the current driver; GTX 750 to 10-series the 580
  legacy branch; older cards stay on `nouveau`. Hybrid-graphics laptops need extra settings
  this repo does not include.
- **Chrome is the only unfree app** (plus Nvidia drivers when present); anything else unfree fails the build.
- **Passwords live in the fleet repo**, so users cannot change their own.

## Working on this repo

```
flake.nix            lib.mkFleet, the fleet-repo template, checks
lib/mkFleet.nix      lib.mkFleet: a fleet repo's files into systems, a Colmena hive, the installer and the fleet CLI
lib/set-secret.nix   set-secret, with the fleet's sops config
lib/tailcat-login.nix  what an SSH session over Tailcat runs: a login, so NixOS's PATH is there
lib/guide.nix        the guided fleet, and the list of settings it offers (from modules/options.nix)
lib/tui/             the guided fleet's app (Go: Bubble Tea, Lip Gloss, huh) and its plain mode, with its tests
modules/options.nix  every setting a fleet repo can hold: the contract that keeps updates safe
tests/fleet/         a fleet repo from the first release; every release must still evaluate it
tests/identity/      the keys a fixed seed derives; every release must derive the same
tests/secrets/       a fleet whose machines need secrets of their own
tests/settings.sh    every setting, with every value `fleet set` offers for it
tests/journeys.sh    the journeys, run as you run them; tests/journeys/expected is what they leave
tests/terminal.py    guided `fleet set` in a terminal: typing to search, going back, running it
lib/fleet/           the fleet command: small steps, and each machine's programs built from its config
modules/             what every machine gets (access.nix decides how it is reached)
installer/           the fleet's kexec installer and USB image: carry a machine's identity across the switch
scripts/             the journeys (journeys.txt), fleet-config, set-secret
template/            the skeleton of a fleet repo (`nix flake new -t`)
docs/                tutorials, how-to guides, reference, explanation
```

`nix flake check` runs the tests (a few minutes, offline):

| Check | What it holds to |
| --- | --- |
| `example-defaults`, `example-host`, `boot-loaders` | `tests/fleet`, a repo from the first release, still evaluates unchanged, to a full system, with every boot loader |
| `installer`, `template` | The installer evaluates; the template's settings are real ones, with valid values, and its uninstalled machine is left out of `nixosConfigurations` |
| `example-checks` | `tests/fleet`'s own `nix flake check`, as a fleet repo runs it after an update |
| `secrets` | The secrets the machines declare, which `fleet secret` asks for, include a machine's own users, Wi-Fi and access settings (`tests/secrets`) |
| `identity` | The keys derived from a fixed seed are the very ones derived before (`tests/identity/expected`): an update never changes a machine's identity or Tailcat address |
| `guide` | shellcheck on the scripts, and the app's tests: every shipped journey parses, the workspace keeps answers and deletes secrets, keypresses on a form (a password typo caught, fixed with shift+tab) |
| `settings` | Every setting `fleet set` offers, with every value it offers, applies and lands in the JSON (over 2,000 values); wrong ones are refused |
| `journeys` | `new`, `init`, `setup`, `add`, `set`, `user-add`/`-remove`, `wifi-add`/`-remove`, `secret` and `remove`, run as you run them (secrets typed on stdin, encrypted with sops), leave `tests/journeys/expected`; then `fleet set` in a terminal, searched by typing and gone back through |
| `journeys-result` | That repo evaluates to a full system |

`nix flake check --no-build` only evaluates them, in seconds.

Before a release, also boot the example machine in a VM (needs KVM, a few minutes):
`nix build .#boot-test`. It boots `tests/fleet`'s machine with every fleet module, and checks
that its people exist, SSH answers, and its admin may use sudo. Remote installs and real
hardware still need a real run: see the status note above.
