# Your fleet repo: files and settings

*Reference: the layout of a private fleet repo, `site.nix`, and the per-machine options.*

## Layout

```
flake.nix            inputs.fleet = the template; outputs = fleet.lib.mkFleet { ... }
site.nix             fleet-wide settings: time zone, locale, admins, access defaults, users
hosts.nix            the inventory: machine name -> its NixOS settings
hosts/<name>/        only what fleet records about a machine (and an optional default.nix)
  facter.json        its hardware report (nixos-facter), recorded by fleet install
  install.json       facts fixed at install time: stateVersion, bootLoader
  identity.json      its public identity (SSH key, age recipient, fleet Tailcat client), recorded by fleet
secrets/fleet.yaml   the fleet seed (random, made once), encrypted to the admins only
secrets/common.yaml  encrypted with sops: Tailscale auth key, password hashes, Wi-Fi passphrases, fallback keys
extra/<name>/        legacy: identity keys from before the fleet seed. Gitignored, optional
```

Nothing secret per machine is stored. Each machine's identity key, Tailcat key (and so its
address) and provisioning SSH key are derived from the seed, the host name and a generation
number. See [Security model](../explanation/security.md#secrets).

## `lib.mkFleet`

```nix
fleet.lib.mkFleet {
  site = import ./site.nix;
  hosts = import ./hosts.nix;  # the machines: name -> NixOS module
  hostsDir = ./hosts;          # what fleet records about each machine
  secretsFile = ./secrets/common.yaml;
  modules = [ ];               # optional: extra NixOS modules for every machine
  system = "x86_64-linux";     # optional
}
```

The machines are the names in `hosts`, plus any directory in `hostsDir` that has a
`default.nix`. It returns:

| Output | What it is |
| --- | --- |
| `nixosConfigurations`, `colmenaHive` | Every machine, for `nixos-rebuild` and `colmena` |
| `packages.<system>.installer` | The fleet's kexec installer |
| `packages.<system>.installerBoot`, `installerImage` | The installer as a Limine USB image, without any machine's identity. `fleet image` adds that |
| `packages.<system>.fleet`, `set-secret` | The CLI and the secrets helper |
| `apps.<system>.fleet`, `devShells.<system>.default` | `nix run .#fleet`, and the dev shell |
| `fleetMeta` | Read by `fleet`: `hosts`, `sopsAdmins`, `sopsConfig` (sops's config, also given to the dev shell and tools as `SOPS_CONFIG`), `missingIdentities` |

## `site.nix`

| Setting | Meaning |
| --- | --- |
| `timeZone` | IANA zone, e.g. `"America/Toronto"`. The build refuses `"CHANGE_ME"` |
| `locale` | e.g. `"en_US.UTF-8"` |
| `keyboardLayout` | e.g. `"us"` |
| `secrets.admins` | Age public keys (`age1...`) of the people who may decrypt everything, including the fleet seed. Get yours with `age-keygen -y "$SOPS_AGE_KEY_FILE"` |
| `secrets.agePlugins` | Age plugins your key needs, by name: `"yubikey"`, `"tpm"`, `"ledger"`, `"fido2-hmac"`, `"openpgp-card"`, … (nixpkgs' `age-plugin-<name>`). Added to the dev shell, `fleet` and `set-secret`. Default: none (a plain age key) |
| `deployUser` | The admin account `fleet` and Colmena log in as. Must have `sshKeys` |
| `access` | Fleet-wide access defaults, including `access.tailcat.region`. See [Access settings](access.md) |
| `wifi` | Wi-Fi networks every machine and the fleet installer join at boot: `<name> = { ssid = "..."; hidden = false; }`. Passphrase in secrets as `wifi-<name>`. WPA2/WPA3-Personal only. Default: none |
| `users` | Every account, on every machine. See below |

### Users

| Attribute | Meaning | Default |
| --- | --- | --- |
| `description` | display name | the user name |
| `admin` | sudo, and may use nix | `false` |
| `sshKeys` | public keys allowed to log in with SSH | none |
| `extraGroups` | extra groups | none |
| `password` | log in with a password (hash in secrets as `password-hash-<name>`) | `true` for regular users, `false` for admins |

Accounts not listed are removed from the machines (their files in `/home` stay). Root's
password is locked.

## Secrets (`secrets/common.yaml`)

| Key | Needed when |
| --- | --- |
| `tailscale-auth-key` | any machine has `access.tailscale.enable`. Reusable, pre-approved, tagged |
| `password-hash-<user>` | for each user with `password = true` |
| `wifi-<network>` | for each network in `wifi` (site.nix or a machine's `machine.wifi`). The build fails without it |
| `tailcat-key-<host>` | for each machine with `access.tailcat.fallback`. Written by `fleet`: do not set it yourself |

Set the others with `set-secret value <name>` or `set-secret password <user>`. Values are typed
with echo off and never written to disk unencrypted.

## Per-machine options

Set these in a machine's entry in `hosts.nix` (or its `hosts/<name>/default.nix`).

| Option | Default | Meaning |
| --- | --- | --- |
| `machine.disk.manage` | `true` | Partition and format the disk (`fleet install`). `false` keeps the existing disks (`fleet adopt`) |
| `machine.disk.device` | the largest internal disk | The disk to wipe. Chosen from the hardware report: USB disks are ignored, a `/dev/disk/by-id/...` path is preferred, and a tie for largest is an **error** (set it yourself) |
| `machine.disk.encrypt` | `true` | LUKS2 on the root filesystem. Turn off on machines nobody can type a passphrase into |
| `machine.disk.bootMode` | from the hardware report | `"uefi"` or `"bios"` |
| `machine.boot.loader` | `"limine"` | `"limine"` (UEFI and legacy BIOS), `"systemd-boot"` (UEFI only) or `"grub"`. Fixed at install time: `install.json` records it and the machine keeps it. Reinstall to change. On legacy BIOS, `/boot` is a FAT partition unless the loader is GRUB |
| `machine.wifi` | `wifi` from `site.nix` | The Wi-Fi networks this machine joins at boot, as NetworkManager system profiles. `{ }` for none. The installer always joins the networks in `site.nix` |
| `machine.identity.generation` | `1` | Bump to rotate the machine's identity key |
| `machine.graphics.virtual3d` | `null` (detect) | VMs only: whether the virtual GPU has 3D (virgl). Detected at every boot from the kernel log, since it depends on how the host runs the VM; set `true`/`false` to fix it. The result is in `/run/fleet/graphics` |
| `machine.browser.chromeFlags` | `[ ]` | Extra Chrome flags. The graphics flags are added by Chrome's launcher at every start: the virtual GPU on 3D VMs, Chrome's own software renderer (so WebGL works) on VMs without 3D, nothing on physical machines |
| `hardware.facter.reportPath` | `hosts/<name>/facter.json` if it exists | Set automatically |
| `system.stateVersion` | from `install.json` | Recorded at install. For an adopted machine, set it to the existing value |
| `access.*` | from `site.nix` | See [Access settings](access.md) |

## Snapshots

On machines installed by `fleet install`, snapper keeps two configs: `home` (`/home`) and
`root` (`/`). `snapper list` shows `/`, and `snapper -c home list` shows `/home`.
