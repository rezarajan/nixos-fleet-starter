# Your fleet repo: files and settings

*Reference: the layout of a private fleet repo, its settings, and how it stays updatable.*

## Layout

```
flake.nix            inputs.fleet = the template; outputs = fleet.lib.mkFleet { root = ./.; }
site.json            fleet-wide settings: every machine's defaults, people, Wi-Fi, admins
hosts.json           the machines: name -> its own settings
hosts/<name>/        what fleet records about a machine (and an optional default.nix)
  facter.json        its hardware report (nixos-facter), recorded by fleet install
  install.json       facts fixed at install time: stateVersion, bootLoader
  identity.json      its public identity (SSH key, age recipient, fleet Tailcat client), recorded by fleet
secrets/fleet.yaml   the fleet seed (random, made once), encrypted to the admins only
secrets/common.yaml  encrypted with sops: Tailscale auth key, password hashes, Wi-Fi passphrases, fallback keys
```

Nothing secret per machine is stored. Each machine's identity key, Tailcat key (and so its
address) and provisioning SSH key are derived from the seed, the host name and a generation
number. See [Security model](../explanation/security.md#secrets).

## `lib.mkFleet`

```nix
fleet.lib.mkFleet {
  root = ./.;                  # the repo; mkFleet knows the file names
  modules = [ ];               # optional: extra NixOS modules for every machine
  systems = [ "x86_64-linux" "aarch64-linux" ];  # optional: what `nix flake show` lists
}
```

The machines are the names in `hosts.json`, plus any directory in `hosts/` with a
`default.nix` (a NixOS module, for what the settings cannot say). It returns:

| Output | What it is |
| --- | --- |
| `nixosConfigurations`, `colmenaHive` | Every installed machine (its hardware is recorded in `hosts/<name>/facter.json`), for `nixos-rebuild` and `colmena` |
| `packages.<system>.<machine>` | An installed machine's system (`toplevel`), for its own architecture: `system` if it sets one, else its hardware report's. `nix flake show` only evaluates it: nothing is built or fetched |
| `checks.<system>` | `nix flake check`: `host-<machine>` evaluates each installed machine to its full system (nothing is built); `settings` evaluates every machine's settings, installed or not |
| `packages.<system>.installer` | The fleet's kexec installer (x86_64 only) |
| `packages.<system>.installerBoot`, `installerImage` | The installer as a Limine USB image, without any machine's identity. `fleet image` adds that |
| `packages.<system>.fleet`, `set-secret` | The CLI and the secrets helper |
| `apps.<system>.fleet`, `devShells.<system>.default` | `nix run .#fleet`, and the dev shell |
| `legacyPackages.<system>.fleet` | Each machine's `fleet` programs (`hosts.<machine>.install`, ...), `sopsConfig`, sops's config, read again by `fleet sync` (tools get it as `SOPS_CONFIG`), and `secrets`, the secrets the machines need |

A machine you added but have not installed has its `fleet` programs, but no system yet: it
needs its hardware report first. So `nix flake check` and `colmena apply` work while it waits.

## Settings

Every setting is declared in [`modules/options.nix`](../../modules/options.nix), with its
type and default. `site.json` sets them for every machine; a machine's entry in `hosts.json`
overrides any of them for that machine (in a `hosts/<name>/default.nix`, they are `fleet.*`).
`fleet set` lists them all with their valid values, and changes them; you can also edit the
files by hand. A misspelled setting or a wrong value stops the build, naming it.

| Setting | Default | Meaning |
| --- | --- | --- |
| `timeZone` | none | IANA zone, e.g. `"America/Toronto"`. The build refuses `"CHANGE_ME"` |
| `locale` | `"en_US.UTF-8"` | Language and formats |
| `keyboardLayout` | `"us"` | Keyboard layout |
| `deployUser` | `"admin"` | The admin account `fleet` and Colmena log in as. Must have `sshKeys` |
| `secrets.admins` | `[]` | Age recipients (`age1...`) who may decrypt everything, the fleet seed included: `age-keygen -y "$SOPS_AGE_KEY_FILE"`. Fleet-wide only |
| `secrets.agePlugins` | `[]` | Age plugins your key needs, by name: `"yubikey"`, `"tpm"`, … (nixpkgs' `age-plugin-<name>`), wherever sops runs. Fleet-wide only |
| `users` | `{}` | Every account, on every machine. See below |
| `wifi` | `{}` | Wi-Fi networks the machines and the fleet installer join at boot: `"office": { "ssid": "Office Wi-Fi" }` (and `"hidden": true` if it is). Passphrase: the secret `wifi-<name>`. WPA2/WPA3-Personal only. A machine's own `wifi` replaces the list (`{}` for none); the installer joins `site.json`'s |
| `access.*` | | How a machine is reached. See [Access settings](access.md) |
| `system` | its hardware report's, else every `systems` entry | A machine's CPU architecture: `x86_64-linux` or `aarch64-linux`. Picks which system `nix flake show` lists and the machine is built as. `fleet install` and `fleet adopt` check the real machine (`uname -m`) first |
| `disk.manage` | `true` | Partition and format the disk (`fleet install`). `false` keeps the existing disks (`fleet adopt`) |
| `disk.device` | the largest internal disk | The disk to wipe. Chosen from the hardware report: USB disks are ignored, a `/dev/disk/by-id/...` path is preferred, and a tie for largest is an **error** (set it yourself) |
| `disk.encrypt` | `true` | LUKS2 on the root filesystem. Turn off on machines nobody can type a passphrase into |
| `disk.bootMode` | from the hardware report | `"uefi"` or `"bios"` |
| `boot.loader` | `"limine"` | `"limine"` (UEFI and legacy BIOS), `"systemd-boot"` (UEFI only) or `"grub"`. Fixed at install time: `install.json` records it and the machine keeps it. On legacy BIOS, `/boot` is a FAT partition unless the loader is GRUB |
| `identity.generation` | `1` | Raise to rotate the machine's identity key (then reinstall or re-adopt it) |
| `graphics.virtual3d` | `null` (detect) | VMs only: whether the virtual GPU has 3D (virgl). Detected at every boot from the kernel log; set `true`/`false` to fix it. The result is in `/run/fleet/graphics` |
| `browser.chromeFlags` | `[]` | Extra Chrome flags. Chrome's launcher adds the graphics flags itself: the virtual GPU on 3D VMs, its own software renderer on VMs without 3D |

The fleet installer (`fleet install`, `fleet image`) is x86_64 only; an aarch64 machine joins
with `fleet adopt`. An adopted machine sets `system.stateVersion` (its existing value) in its
`hosts/<name>/default.nix`; an installed one gets it from `install.json`.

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
colmena apply           # when you are happy with it
```

`fleet update` runs the same three. Nothing in the repo has to change, because the template
keeps one contract with every repo made from it:

- **`flake.nix` never changes.** mkFleet decides the file names.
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
(`hosts/<name>/default.nix`, `modules`) is yours: NixOS's own renames reach it on a new NixOS
release, and `nix flake check` names them.

## Secrets (`secrets/common.yaml`)

| Key | Needed when |
| --- | --- |
| `tailscale-auth-key` | any machine has `access.tailscale.enable`. Reusable, pre-approved, tagged |
| `password-hash-<user>` | for each user with `password` |
| `wifi-<network>` | for each network in `wifi`. The build fails without it |
| `tailcat-key-<host>` | for each machine with `access.tailcat.fallback`. Written by `fleet`: do not set it yourself |

Set the others with `fleet secret`, or `set-secret value <name>` and `set-secret password
<user>`. Values are typed with echo off and never written to disk unencrypted.

## Snapshots

On machines installed by `fleet install`, snapper keeps two configs: `home` (`/home`) and
`root` (`/`). `snapper list` shows `/`, and `snapper -c home list` shows `/home`.
