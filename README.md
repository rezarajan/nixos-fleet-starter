# NixOS Fleet Starter

**Your office's workstations, declared in one repo, installed and managed from anywhere.**

KDE Plasma desktops, and servers without one, on NixOS (x86 and ARM), set up and updated
entirely over the network. Nobody needs to be at the machine, and you don't need to be on its
network. Describe your machines and people in a
small private repo, and one command does the rest.

```bash
fleet image front-desk --out front-desk.img   # a small image for a brand-new PC
fleet install front-desk                       # from anywhere: wipe, install, verify
fleet deploy                                   # later: update every machine
```

This repo holds the machinery (installer, `fleet` command, desktop setup) and a starting point
for your own fleet repo. **Your fleet lives in a private repo** made from it; it holds no real
machines, keys or secrets itself. You get updates with `nix flake update`, checked by
`nix flake check`, and your repo never has to change for one.

| | |
| --- | --- |
| **Desktop** | NixOS 26.11 · KDE Plasma 6 (Wayland) · Chrome · office suite (pdfcraft, wordcraft, gridcraft) · OBS · Ghostty |
| **Reach** | Tailscale, with [Tailcat](https://tailscale.com/blog/tailcat) as a second way in while provisioning. Per machine: Tailscale, OpenSSH, or in-person only |
| **Deploy** | Tags, a canary first, many machines at once, from your laptop. A machine that a deploy cuts off goes back by itself |
| **Install** | One command, over the network. Bare metal from a [small image that runs in memory](docs/explanation/maintenance-mode.md) (about 150 MB, put together from layers), or any running Linux. A lost connection stops nothing. `fleet adopt` takes over a NixOS install and keeps its disk |
| **Identity** | Every machine's keys derived from one fleet seed: nothing per machine to store or copy |
| **Disks** | btrfs, hourly snapshots of `/` and `/home`, optional encryption. Limine boot loader by default (systemd-boot or GRUB selectable); UEFI or legacy BIOS |
| **Hardware** | Detected per machine: drivers, firmware, GPUs (incl. Nvidia), VM guest tools, 3D in VMs |
| **People** | Defined once, the same on every machine. Passwords stored encrypted |
| **Machines** | Sealed (only the fleet changes them), open (each also has its own `/etc/nixos`, `sudo nixos-rebuild switch` works there), or local (installed once, then on their own) |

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
flake.nix                      imports this repo as `fleet`; never needs editing
site.json                      your fleet: time zone, admins, how machines are reached, people
shared/default.nix             your NixOS configuration for every machine
hosts/
  managed/<name>/              a machine the fleet keeps configuring (fleet deploy)
    host.json                  its settings: "sealed": true or false, disk, access…
    configuration.nix          its own NixOS configuration, as on any NixOS machine
    hardware-configuration.nix reads facter.json; add hardware settings here
    facter.json                its hardware, recorded by fleet (fleet hardware to redo it)
    install.json, identity.json  recorded by fleet at install: leave them
  local/<name>/                a machine installed once, then on its own: the same files
secrets/                       encrypted secrets (`set-secret` writes them), a machine's own in hosts/
extensions/<name>.nix          optional: your own layers for the installer images (fleet factory)
installer.nix                  optional: what every installer image of yours gets
journeys.txt                   optional: your own commands in guided `fleet`
secrets/common.yaml.example    what the secrets look like, unencrypted
```

**Every change you make goes in these files, never in this repo**, so there is nothing to fork and
an update cannot conflict with your changes: it only moves `flake.lock`. `fleet set` and
`fleet secret` change any setting or secret from one place
([what goes where](docs/reference/fleet-repo.md#where-a-change-goes)).

A machine's folder is shaped like `/etc/nixos`, and is one on the machine itself unless the
machine is sealed:

| A machine that is | Is changed by | Has an `/etc/nixos` | For |
| --- | --- | --- | --- |
| **sealed** (`"sealed": true`) | the fleet only: this repo, deployed by `fleet deploy` or CI | no | servers, labs, kiosks: the repo is the whole truth |
| **open** (the default) | the fleet *and* its owner: `fleet deploy` sends the fleet's part, the owner changes `configuration.nix` there | yes: `sudo nixos-rebuild switch` works | personal and development machines |
| **local** (in `hosts/local/`) | its owner, once it is installed | yes | a one-off install that never hears from the fleet again |

A machine's `/etc/nixos` holds its own files and the fleet's part of it (`flake.nix`,
`flake.lock`, `fleet/`), never the fleet repo or other machines. It builds exactly the system
the repo builds for it. Guides: [a sealed fleet](docs/how-to/run-a-sealed-fleet.md),
[open machines](docs/how-to/keep-open-machines.md),
[local machines](docs/how-to/install-a-local-machine.md); how it works, step by step:
[how machines are kept](docs/explanation/how-machines-are-kept.md).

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
set-secret value tailscale-oauth-secret     # fleet issues each machine's Tailscale key with it (docs/reference/access.md)
set-secret password alice                   # once per person who logs in with a password
set-secret value wifi-office                # once per Wi-Fi network in site.json, if any (or: fleet secret)
```

### 4. Add a machine

```bash
fleet add            # asks the name, sealed, open or local, and whether to encrypt its disk
fleet set            # anything else: pick the machine, the setting, then a valid value
```
It is a folder, `hosts/managed/front-desk/` (or `hosts/local/`): a `host.json` (`{}` means the
fleet defaults) and the two standard NixOS files to start from. A machine's CPU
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
the temporary access it used. Commit what it recorded in `hosts/` and `secrets/`. An open or
local machine starts with its own `/etc/nixos`, made from its folder.

### 6. Day to day

```bash
fleet deploy                       # deploy changes to every installed machine
fleet deploy @lab --canary lab-01  # those tagged lab, lab-01 first
fleet status                       # what each machine runs, and whether it answers
fleet update                       # update everything, check it, then deploy
fleet connect front-desk           # a shell on a machine
fleet hardware front-desk          # after a hardware change: record it again
fleet fetch front-desk             # an open machine's own changes, into the repo
```

## Two ways to work: Nix, or guided

The guided `fleet` is a front end, not a second system. Every journey runs the commands below,
on the same files (`site.json`, `hosts/`, `shared/`, `secrets/`), so you can switch between
the two at any time. [`scripts/journeys.txt`](scripts/journeys.txt) shows each journey's commands.

| Task | With Nix | Guided |
| --- | --- | --- |
| Change a setting | edit `site.json` or `hosts/managed/<name>/host.json` (or its `configuration.nix`) | `fleet set` |
| Check the fleet | `nix flake check` | (part of `fleet update`) |
| Update the template | `nix flake update && nix flake check` | `fleet update` |
| Deploy | `fleet deploy` (sealed machines: `colmena apply` works too) | `fleet deploy` |
| Hardware changed | `fleet hardware <host>`, or `sudo fleet-hardware` on an open machine | `fleet hardware` |
| Build a machine | `nix build .#<host>` | |
| Secrets | `set-secret value <name>`, `set-secret password <user>` | `fleet secret` |
| Install, adopt | `fleet install <host>`, `fleet adopt <host>` | `fleet install`, `fleet usb`, `fleet reach`, `fleet adopt` |

`nix flake check` in your fleet repo evaluates every installed machine to its full system
(nothing is built, so it takes seconds), and every machine's settings: a misspelled setting or
a wrong value fails it, naming the file. A machine you have added but not installed yet has
its `fleet` commands, but no system yet: it shows up in `nixosConfigurations`, `packages` and
`fleet deploy` once its hardware is recorded (its `facter.json`).

For everything the settings cannot say, write NixOS settings for every machine in
`shared/default.nix`, or for one machine in its `configuration.nix`. Both reach the machine's
`/etc/nixos`. (`fleet.lib.mkFleet`'s `modules` argument still works, for the repo's own builds
only: an open machine's own rebuild would not have them, so prefer `shared/`.) To choose your
own nixpkgs, add a `nixpkgs` input and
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
    participant PC as The machine
    participant Inst as Maintenance mode (in RAM)

    Note over You: fleet install derives the host's keys from the fleet seed.<br/>They live in a RAM folder for this one command.
    alt Bare metal
        You->>PC: fleet image writes a USB stick, someone boots the machine from it
        PC->>Net: comes up as the host name and on its derived Tailcat address
    else Machine already reachable
        You->>PC: --via route, or its tailnet name, or its derived Tailcat address
    end
    You->>Net: connect (tailnet name first, then Tailcat address)
    alt Booted from the stick
        Note over PC,Inst: in maintenance mode already, no switch needed
    else Any other system
        You->>PC: carry identity over: Tailscale state, identity key, Tailcat key
        You->>PC: switch to maintenance mode with kexec
        PC--xNet: old system gone
        Inst->>Net: back as the SAME tailnet device and the SAME Tailcat address
    end
    You->>Inst: record hardware (hosts/host/facter.json) and install facts (install.json)
    You->>Inst: build, then hand over the plan and what no binary cache has
    Inst->>Inst: partition, install, keep the Tailscale state and Tailcat key, reboot
    Note over You,Inst: a lost connection stops nothing: fleet connects again and goes on
    PC->>Net: new system, same tailnet device, same Tailcat address
    You->>PC: verify each access path on its own
    alt all verified
        You->>PC: remove the provisioning Tailcat key
        You->>You: delete the RAM folder
    else something failed
        Note over You,PC: Tailcat stays up so you can fix it
    end
```

The full version, with the reasons behind each step: [How remote provisioning keeps its
connection](docs/explanation/remote-provisioning.md).

> **Status:** local VM tests cover installs over a tailnet (Headscale in place of Tailscale), from
> images and from a running Linux, interrupted in every way listed under `image-test` below; the
> deploy of a sealed machine and its undo; joining a tailnet with an issued key; and a server with
> two mirrored disks, booted again from one after the other was wiped. An earlier installer was also
> run by hand on virtual machines over Tailscale itself, OpenSSH and Tailcat, with `fleet adopt`, the
> fallback watchdog, and open machines rebuilt on themselves; those runs have not been repeated with
> today's maintenance mode. With it, one install was run by hand with the real `fleet` command: a VM
> behind NAT, over Tailcat's public relays, fetching from cache.nixos.org. Another was a desktop on a
> libvirt VM with a legacy BIOS, over Tailscale's own service, with the image first in the boot order.
> Still to test: real hardware (Wi-Fi was joined with simulated radios), ARM (it evaluates;
> `arm-test` needs a computer that can build for ARM), and a cloud provider.

## Repos from before machine folders

A fleet repo with a `hosts.json` (and `hosts/<name>/`) keeps working through
`nix flake update fleet`: its machines are read as sealed, and build the very same systems.
`fleet migrate` (or `nix run . -- migrate`) moves them into `hosts/managed/<name>/`, still
sealed, with a `configuration.nix` each (a `default.nix` is imported by it). Set a machine's
`sealed` to `false` and deploy it to give it its own `/etc/nixos`.

## Documentation

| | |
| --- | --- |
| **Tutorial**: learn by doing | [Your first fleet: one VM, installed over Tailscale](docs/tutorials/your-first-fleet.md) |
| **How-to guides**: get a task done | [Add a machine](docs/how-to/add-a-machine.md) · [Run a sealed fleet](docs/how-to/run-a-sealed-fleet.md) · [Keep open machines](docs/how-to/keep-open-machines.md) · [Run servers and cloud machines](docs/how-to/run-servers-and-cloud-machines.md) · [Install a local machine](docs/how-to/install-a-local-machine.md) · [Install a machine remotely](docs/how-to/install-a-machine.md) · [Install bare metal with a USB stick](docs/how-to/install-bare-metal-with-a-usb-stick.md) · [Adopt an existing NixOS install](docs/how-to/adopt-a-machine.md) · [Reach a machine not on your tailnet](docs/how-to/reach-a-machine-not-on-your-tailnet.md) · [Recover when provisioning stops](docs/how-to/recover-from-a-failed-run.md) · [Day to day](docs/how-to/day-to-day.md) |
| **Reference**: look something up | [The `fleet` command](docs/reference/fleet-cli.md) · [Guided `fleet`](docs/reference/fleet-guided.md) · [Access settings](docs/reference/access.md) · [Your fleet repo and its settings](docs/reference/fleet-repo.md) |
| **Explanation**: understand why | [How machines are kept: sealed, open and local](docs/explanation/how-machines-are-kept.md) · [How remote provisioning keeps its connection](docs/explanation/remote-provisioning.md) · [Maintenance mode and the image factory](docs/explanation/maintenance-mode.md) · [Security model](docs/explanation/security.md) |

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
lib/mkFleet.nix      lib.mkFleet: a fleet repo's files into systems, a Colmena hive, each machine's /etc/nixos (exports), the images and the fleet CLI
lib/machine.nix      one machine's modules, the same in the repo and in its /etc/nixos; lib.mkMachine builds the latter
lib/set-secret.nix   set-secret, with the fleet's sops config
lib/tailcat-login.nix  what an SSH session over Tailcat runs: a login, so NixOS's PATH is there
lib/guide.nix        the guided fleet, and the list of settings it offers (from modules/options.nix)
lib/tui/             the guided fleet's app (Go: Bubble Tea, Lip Gloss, huh) and its plain mode, with its tests
modules/options.nix  every setting a fleet repo can hold: the contract that keeps updates safe
modules/machine-tools.nix  fleet-hardware, on every machine
tests/fleet/         a fleet repo from the first release; every release must still evaluate it
tests/migrated/      tests/fleet after fleet migrate
tests/layout/        a repo with every kind of machine: sealed, open, local, and one from hosts.json
tests/layout-export/ an open machine's /etc/nixos, exported from tests/layout
tests/identity/      the keys a fixed seed derives; every release must derive the same
tests/secrets/       a fleet whose machines need secrets of their own
tests/servers/       a fleet of servers: no Tailscale, no desktop, tags, a mirrored disk, a secret of one machine
tests/rollout.sh     fleet deploy's rollout: which machines, the canary, what a failure stops
tests/deploy-vm.nix  a deploy between VMs, and a machine that undoes a bad one
tests/tailscale-vm.nix  a machine joins a tailnet with an issued key, in VMs
tests/authkey.sh     how a machine gets its Tailscale key, against a stand-in for Tailscale's API
tests/arm.nix        an ARM machine, built, and its installer booted
tests/settings.sh    every setting, with every value `fleet set` offers for it
tests/journeys.sh    the journeys, run as you run them; tests/journeys/expected is what they leave
tests/terminal.py    guided `fleet set` in a terminal: typing to search, going back, running it
lib/fleet/           the fleet command: small steps, and each machine's programs built from its config
modules/             what every machine gets (access.nix decides how it is reached)
installer/           maintenance mode, and the factory that composes its images from layers (extensions/)
scripts/             the journeys (journeys.txt), fleet-config, set-secret
template/            the skeleton of a fleet repo (`nix flake new -t`)
docs/                tutorials, how-to guides, reference, explanation
```

`nix flake check` runs the tests (a few minutes, offline):

| Check | What it holds to |
| --- | --- |
| `example-defaults`, `example-host`, `boot-loaders` | `tests/fleet`, a repo from the first release, still evaluates unchanged, to a full system, with every boot loader |
| `installer`, `template` | Maintenance mode evaluates; the template's settings are real ones, with valid values, and its uninstalled machine is left out of `nixosConfigurations` |
| `example-checks` | `tests/fleet`'s own `nix flake check`, as a fleet repo runs it after an update |
| `secrets` | The secrets the machines declare, which `fleet secret` asks for, include a machine's own users, Wi-Fi and access settings (`tests/secrets`) |
| `identity` | The keys derived from a fixed seed are the very ones derived before (`tests/identity/expected`): an update never changes a machine's identity or Tailcat address |
| `guide` | shellcheck on the scripts, and the app's tests: every shipped journey parses, the workspace keeps answers and deletes secrets, keypresses on a form (a password typo caught, fixed with shift+tab) |
| `settings` | Every setting `fleet set` offers, with every value it offers, applies and lands in the JSON (over 2,000 values); wrong ones are refused |
| `journeys` | `new`, `init`, `setup`, `add` (sealed, open and local), `set`, `user-add`/`-remove`, `wifi-add`/`-remove`, `secret` and `remove`, run as you run them (secrets typed on stdin, encrypted with sops), leave `tests/journeys/expected`; then `fleet set` in a terminal, searched by typing and gone back through |
| `journeys-result` | That repo evaluates to a full system |
| `layout` | `tests/layout`: each kind of machine is read as it says (sealed, open, local, from `hosts.json`), and only the sealed ones are in the Colmena hive |
| `export` | An open machine's `/etc/nixos` is `tests/layout-export/laptop` file for file, and builds the very system the repo builds for it |
| `authkey` | A machine gets its own Tailscale key, the fleet's, or one issued with an OAuth client or a trusted issuer's token |
| `servers` | `tests/servers`: an ARM machine, tags, no desktop, a custom disk layout and a machine's own secret come out as declared |
| `rollout` | `fleet deploy` picks the machines it should, stops after a bad canary and only then, and ends with the right status |
| `factory` | The same schematic is the same image, whatever the order it is written in; a fleet's own extension is in the catalogue and a layer of its own; an unknown one is refused by name |
| `format` | `nix fmt` has nothing to change |
| `migrate` | `fleet migrate` turns `tests/fleet` into `tests/migrated`, file for file, and its machine builds the same system |

`nix flake check --no-build` only evaluates them, in seconds.

Before a release, run these too. They need KVM (the ARM one does not) and a few minutes each:

- `nix build .#deploy-test` deploys between two VMs, and holds a machine to undoing a deploy that
  cuts it off or fails.
- `nix build .#image-test` installs machines from their images over a tailnet (Headscale), whole: the
  connection is cut in the middle, `fleet install` is killed and started again, the power goes, the
  image is started again after the install, a machine starts from an image for any machine, one starts
  from the network with a legacy BIOS, and one that runs another Linux is switched over with kexec. Each must end as the same tailnet device.
  And a machine without a cable joins Wi-Fi in maintenance mode.
- `nix build .#tailscale-test` joins a machine to a tailnet (Headscale) with a key issued for it,
  reboots it, and brings it back after it was removed.
- `nix build .#install-test` partitions two disks as a mirror, installs `tests/servers`' database
  server on them with disko, and boots it; then wipes one disk, and it boots from the other.
- `nix build .#arm-test` builds an ARM machine and boots its image,
  emulated. It needs a computer that
  [can build for ARM](docs/how-to/run-servers-and-cloud-machines.md#arm-machines).
- `nix build .#boot-test` boots `tests/fleet`'s machine with every fleet module, and checks that its
  people exist, SSH answers, and its admin may use sudo.

Remote installs and real hardware still need a real run: see the status note above.

## License

[Apache 2.0](LICENSE): use it, change it and share it freely.
