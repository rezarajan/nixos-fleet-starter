# Your fleet repo: files and settings

*Reference: the layout of a private fleet repo, its settings, and how it stays updatable.*

## Layout

```
flake.nix              inputs.fleet = the template; outputs = fleet.lib.mkFleet { root = ./.; }
site.json              fleet-wide settings: every machine's defaults, people, Wi-Fi, admins
shared/default.nix     a NixOS module for every machine (it may import more files in shared/)
hosts/managed/<name>/  a machine the fleet keeps configuring: sealed or open
hosts/local/<name>/    a machine installed once, then on its own
  host.json            its own settings, over site.json's ("sealed": true or false)
  configuration.nix    its NixOS module, as in any /etc/nixos (imports what it needs)
  hardware-configuration.nix  reads facter.json; hardware settings of its own
  facter.json          its hardware report (nixos-facter), recorded by fleet install or fleet hardware
  install.json         facts fixed at install time: stateVersion, bootLoader
  identity.json        its public identity (SSH key, age recipient, fleet Tailcat client), recorded by fleet
  …                    any other file of its own, imported by configuration.nix
secrets/fleet.yaml     the fleet seed (random, made once), encrypted to the admins only
secrets/common.yaml    encrypted with sops, to every machine: password hashes, Wi-Fi passphrases
secrets/admin.yaml     encrypted to the admins only: the OAuth client that issues the machines' Tailscale keys
secrets/hosts/<name>.yaml  a machine's own secrets, encrypted to it alone: its fallback key, and yours
extensions/<name>.nix  optional: your own extensions for installer images: NixOS modules, each a layer
installer.nix          optional: a NixOS module added to every installer image
journeys.txt           optional: journeys of your own, added to guided fleet's
```

A machine's name is its folder's name, and its host name. `managed` and `local` cannot be
machine names.

### Sealed, open and local

| | `hosts/managed/`, `"sealed": true` | `hosts/managed/`, `"sealed": false` (default) | `hosts/local/` |
| --- | --- | --- | --- |
| `fleet deploy` | built here, copied over | sends the fleet's part, builds on the machine | refused |
| `/etc/nixos` on it | none | its own: made at install | its own: made at install |
| Its own changes | lost at the next deploy | kept: `configuration.nix` and its other files are its own | kept |
| Back into the repo | | `fleet fetch` | |

### A machine's `/etc/nixos`

`fleet install` makes it from the machine's folder (`fleet export <name> --out <dir>` shows it):

```
/etc/nixos/
  configuration.nix, hardware-configuration.nix, facter.json, …   the machine's own files
  flake.nix      inputs: the fleet template only (as the repo's flake.lock names it);
                 outputs = fleet.lib.mkMachine { root = ./.; }
  flake.lock     the repo's flake.lock: the same template, the same nixpkgs
  fleet/         the fleet's part: machine.json, site.json, host.json, install.json,
                 identity.json, common.yaml and secrets.yaml (encrypted), shared/, README
```

It never holds the fleet repo, another machine, or the fleet seed. `sudo nixos-rebuild switch`
builds exactly the system the repo builds for the machine (the `export` check holds the
template to that). `fleet deploy` replaces `flake.nix`, `flake.lock` and `fleet/`, and keeps
the rest; `fleet fetch` copies the rest back into the repo.

### Repos from before machine folders

A repo with `hosts.json` and `hosts/<name>/` (a machine's entry there, and a directory with a
`default.nix`, is a machine by itself) is read as before: its machines are sealed unless their
settings say `"sealed": false`, and an update never changes what they build. It can also hold
`hosts/managed/` and `hosts/local/` at once; a name in both is an error. `fleet migrate` moves
each machine to `hosts/managed/<name>/` with `"sealed": true`, its files with it, and a
`configuration.nix` that imports its `default.nix` if it had one. An unsealed machine of the
old layout cannot be deployed until it is migrated: it has no `configuration.nix` to send.

Nothing secret per machine is stored. Each machine's identity key, Tailcat key (and so its
address) and provisioning SSH key are derived from the seed, the host name and a generation
number. See [Security model](../explanation/security.md#secrets).

## Where a change goes

Everything you change is in your repo. This template is only an input of its `flake.nix`: you never
edit or fork it, and an update never touches your files.

| To change | Do | It is kept in |
| --- | --- | --- |
| A setting, for every machine | `fleet set`, fleet-wide | `site.json` |
| A setting, for machines alike | `fleet set`, the machine's `tags`; then the tag | `host.json`; `site.json` (`tagged`) |
| A setting, for one machine | `fleet set`, the machine | its `host.json` |
| People, Wi-Fi | `fleet user-add`, `fleet wifi-add`, `fleet set` | `site.json` |
| A secret, of the fleet or of one machine | `fleet secret` | `secrets/` |
| Anything else NixOS can do, on every machine | edit | `shared/default.nix` |
| Anything else NixOS can do, on one machine | edit | its `configuration.nix` |
| What installer images have | `fleet set` | `installer.extensions`, `installer.kernelParams`; your own: `extensions/<name>.nix`, `installer.nix` |
| Guided `fleet`'s commands | edit | `journeys.txt` ([syntax](../../scripts/journeys.txt)) |

Where your NixOS configuration and the template's disagree on an option, `lib.mkForce` makes yours
win.

An [open machine](../how-to/keep-open-machines.md) is the one kind that is also changed somewhere
else: its owner has its `configuration.nix` on the machine, and `fleet fetch` brings that back to
the repo. If this repo should be the only place, make your machines sealed: `fleet set`,
fleet-wide, `sealed`.

## `lib.mkMachine`

```nix
fleet.lib.mkMachine { root = ./.; }   # in a machine's /etc/nixos/flake.nix
```

Reads `root/fleet/` (written by `fleet export`) and the machine's own files, and returns
`nixosConfigurations.<name>` with the same modules, in the same order, as mkFleet gives it.

## `lib.mkFleet`

```nix
fleet.lib.mkFleet {
  root = ./.;                  # the repo; mkFleet knows the file names
  modules = [ ];               # optional: NixOS modules for every machine, in this repo's builds
                               # only (not in an open machine's /etc/nixos: use shared/)
  systems = [ "x86_64-linux" "aarch64-linux" ];  # optional: what `nix flake show` lists
}
```

The machines are the folders in `hosts/managed/` and `hosts/local/` (with a `host.json`), plus,
in the first layout, the names in `hosts.json` and any directory `hosts/<name>/` with a
`default.nix`. It returns:

| Output | What it is |
| --- | --- |
| `nixosConfigurations` | Every installed machine (its hardware is recorded in its `facter.json`), for `nixos-rebuild` |
| `colmenaHive` | The installed sealed machines, for `colmena` (`fleet deploy` takes the open ones itself) |
| `packages.<system>.<machine>` | An installed machine's system (`toplevel`), for its own architecture: `system` if it sets one, else its hardware report's. `nix flake show` only evaluates it: nothing is built or fetched |
| `checks.<system>` | `nix flake check`: `host-<machine>` evaluates each installed machine to its full system (nothing is built); `settings` evaluates every machine's settings, installed or not |
| `packages.<system>.installer` | Maintenance mode for a running system (kexec), for that architecture |
| `packages.<system>.installerBoot`, `installerImage` | Its kernel and layers, and the boot image of them, without any machine's identity. `fleet image` adds that |
| `packages.<system>.fleet`, `set-secret` | The CLI and the secrets helper |
| `apps.<system>.fleet`, `devShells.<system>.default` | `nix run .#fleet`, and the dev shell |
| `legacyPackages.<system>.fleet` | Each machine's `fleet` programs (`hosts.<machine>.install`, ...), `exports.<machine>` (an open or local machine's `/etc/nixos`), `facts` (what Nix makes of each machine: kind, sealed, installed, …), `sopsConfig`, sops's config, read again by `fleet sync` (tools get it as `SOPS_CONFIG`), and `secrets`, the secrets the machines need |

A machine you added but have not installed has its `fleet` programs, but no system yet: it
needs its hardware report first. So `nix flake check` and `fleet deploy` work while it waits.

## Settings

Every setting is declared in [`modules/options.nix`](../../modules/options.nix), with its
type and default. `site.json` sets them for every machine, or for those with a tag; a machine's `host.json` overrides
any of them for that machine (in its `configuration.nix`, they are `fleet.*`).
`fleet set` lists them all with their valid values, and changes them; you can also edit the
files by hand. A misspelled setting or a wrong value stops the build, naming it.

| Setting | Default | Meaning |
| --- | --- | --- |
| `timeZone` | none | IANA zone, e.g. `"America/Toronto"`. The build refuses `"CHANGE_ME"` |
| `locale` | `"en_US.UTF-8"` | Language and formats |
| `keyboardLayout` | `"us"` | Keyboard layout |
| `sealed` | `false` | A machine in `hosts/managed/`: only the fleet changes it, and it has no `/etc/nixos`. `false`: the fleet sends its part to `/etc/nixos`, and the owner changes the rest there. Not for `hosts/local/`; a machine of `hosts.json` is sealed unless it says otherwise |
| `tags` | `[]` | Labels for machines alike, in a machine's `host.json`: they get the settings of `tagged`, and `fleet deploy @<tag>` picks them |
| `tagged` | `{}` | Settings by tag (`fleet set`, the tag), in `site.json`, e.g. `"tagged": { "server": { "desktop": { "enable": false } } }`. They win over `site.json`'s own, and the machine's `host.json` wins over them |
| `desktop.enable` | `true` | KDE Plasma and the desktop apps. `false` for a [server](../how-to/run-servers-and-cloud-machines.md) |
| `deployUser` | `"admin"` | The admin account `fleet` and Colmena log in as. Must have `sshKeys` |
| `secrets.admins` | `[]` | Age recipients (`age1...`) who may decrypt everything, the fleet seed included: `age-keygen -y "$SOPS_AGE_KEY_FILE"`. Fleet-wide only |
| `secrets.agePlugins` | `[]` | Age plugins your key needs, by name: `"yubikey"`, `"tpm"`, … (nixpkgs' `age-plugin-<name>`), wherever sops runs. Fleet-wide only |
| `users` | `{}` | Every account, on every machine. See below |
| `wifi` | `{}` | Wi-Fi networks the machines and the fleet installer join at boot: `"office": { "ssid": "Office Wi-Fi" }` (and `"hidden": true` if it is). Passphrase: the secret `wifi-<name>`. WPA2/WPA3-Personal only. A machine's own `wifi` replaces the list (`{}` for none); its installer image joins the same ones |
| `installer.extensions` | `[]` | Layers of the machine's installer image: `wifi` (on by itself when it has networks), `drivers`, `zfs`, `bcachefs`, or `<name>` for `extensions/<name>.nix`. `fleet factory` lists them |
| `installer.kernelParams` | `[]` | Kernel parameters of its installer image |
| `access.*` | | How a machine is reached. See [Access settings](access.md) |
| `system` | its hardware report's, else every `systems` entry | A machine's CPU architecture: `x86_64-linux` or `aarch64-linux`. Picks which system `nix flake show` lists and the machine is built as. `fleet install` and `fleet adopt` check the real machine (`uname -m`) first |
| `disk.manage` | `true` | Partition and format the disk (`fleet install`). `false` keeps the existing disks (`fleet adopt`) |
| `disk.device` | the largest internal disk | The disk to wipe. Chosen from the hardware report: USB disks are ignored, a `/dev/disk/by-id/...` path is preferred, and a tie for largest is an **error** (set it yourself) |
| `disk.layout` | `"standard"` | `"standard"`: one disk, btrfs with snapshots. `"custom"`: the `disko.devices` in the machine's `configuration.nix`, for RAID, several disks or ZFS |
| `disk.encrypt` | `true` | LUKS2 on the root filesystem. Turn off on machines nobody can type a passphrase into |
| `disk.bootMode` | from the hardware report | `"uefi"` or `"bios"` |
| `boot.loader` | `"limine"` | `"limine"` (UEFI and legacy BIOS), `"systemd-boot"` (UEFI only) or `"grub"`. Fixed at install time: `install.json` records it and the machine keeps it. On legacy BIOS, `/boot` is a FAT partition unless the loader is GRUB |
| `identity.generation` | `1` | Raise to rotate the machine's identity key (then reinstall or re-adopt it) |
| `graphics.virtual3d` | `null` (detect) | VMs only: whether the virtual GPU has 3D (virgl). Detected at every boot from the kernel log; set `true`/`false` to fix it. The result is in `/run/fleet/graphics` |
| `browser.chromeFlags` | `[]` | Extra Chrome flags. Chrome's launcher adds the graphics flags itself: the virtual GPU on 3D VMs, its own software renderer on VMs without 3D |

`fleet install` and `fleet image` work for both architectures, on machines with UEFI (x86 ones
also with BIOS), given a computer that can build for them:
[ARM machines](../how-to/run-servers-and-cloud-machines.md#arm-machines). An
adopted machine sets `system.stateVersion` (its existing value) in its `configuration.nix`; an
installed one gets it from `install.json`.

### Users

| Setting | Default | Meaning |
| --- | --- | --- |
| `description` | the user name | Display name |
| `admin` | `false` | sudo, and may use nix |
| `password` | `true` for people, `false` for admins | Log in with a password (hash in secrets as `password-hash-<name>`) |
| `sshKeys` | `[]` | Public keys allowed to log in with SSH |
| `extraGroups` | `[]` | Extra groups |

Accounts not listed are removed from the machines (their files in `/home` stay). Root's
password is locked.

## Updates never break the repo

An update is two commands, and changes only `flake.lock`:

```bash
nix flake update        # or: nix flake update fleet (the template, with its nixpkgs)
nix flake check         # every installed machine evaluates; every setting is valid
fleet deploy            # when you are happy with it
```

`fleet update` runs the same three. Nothing in the repo has to change, because the template
keeps one contract with every repo made from it:

- **`flake.nix` never changes.** mkFleet decides the file names, and still reads every layout
  it ever read (`hosts.json` too).
- **A new setting has a default** in `modules/options.nix`, so a repo without it means what it
  meant before.
- **A setting is never renamed or removed without notice.** The template keeps the old name
  working with `lib.mkRenamedOptionModule` (the build warns, naming the file and the new name:
  change it with `fleet set`), or says what to do instead with `lib.mkRemovedOptionModule`.

- **A machine's keys never change.** They are derived from the fleet seed; every release must
  derive the same keys from the same seed, or machines would lose their identity, secrets
  and Tailcat address.

The template's `checks` hold it to that: `tests/fleet/` is a fleet repo from the first
release, and every release must evaluate it unchanged, and pass its own `nix flake check`;
`tests/identity/` holds the keys a fixed seed derives. What you write in Nix
(`configuration.nix`, `shared/`, `modules`) is yours: NixOS's own renames reach it on a new NixOS
release, and `nix flake check` names them.

## Secrets (`secrets/common.yaml`)

| Key | Needed when |
| --- | --- |
| `tailscale-auth-key` | never: `fleet` issues the keys. If you store one (reusable, pre-approved, tagged), every machine joins with it instead ([Tailscale keys](access.md#tailscale-keys)) |
| `password-hash-<user>` | for each user with `password` |
| `wifi-<network>` | for each network in `wifi`. The build fails without it |

Set the others with `fleet secret`, or `set-secret value <name>` and `set-secret password
<user>`. Values are typed with echo off and never written to disk unencrypted.

### A machine's own (`secrets/hosts/<name>.yaml`)

Encrypted to that machine and the admins only. `set-secret --host <name> value <secret>` writes
it, and the machine's `configuration.nix` uses it with
`sops.secrets.<secret>.sopsFile = hostSecretsFile;`
([example](../how-to/run-servers-and-cloud-machines.md#a-secret-for-one-machine)). `fleet sync`
keeps the machine's `tailcat-key-<name>` there, if it has `access.tailcat.fallback`.

## Snapshots

On machines installed by `fleet install` with the standard disk layout, snapper keeps two configs: `home` (`/home`) and
`root` (`/`). `snapper list` shows `/`, and `snapper -c home list` shows `/home`.
