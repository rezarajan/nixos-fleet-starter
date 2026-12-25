# How to add a machine

*How-to: give a new machine a place in your fleet repo before installing it.*

## Before you start

The fleet must be set up once, before its first machine
([tutorial](../tutorials/your-first-fleet.md)):

| Needed | Where | Without it |
| --- | --- | --- |
| `SOPS_AGE_KEY_FILE` | your shell: the path of your age key (`age-keygen -o <path>` makes one) | `fleet: set SOPS_AGE_KEY_FILE ...` |
| `secrets.admins` | `site.json`: `age-keygen -y "$SOPS_AGE_KEY_FILE"` | `fleet: set secrets.admins in site.json` |
| `access.tailcat.region` | `site.json` (`tailcat genkey --region=list`), or `access.tailcat.provisioning` off | the build names the setting |
| `tailscale-oauth-secret` | `set-secret value tailscale-oauth-secret`: `fleet` issues each machine's Tailscale key with it ([set it up](../reference/access.md#tailscale-keys)) | `fleet: <name> has no way to join the tailnet` |
| `wifi-<network>`, per network in `wifi` | `set-secret value wifi-<network>` | the build names the secret |

## Steps

1. `fleet add`. The name is its hostname and its tailnet name. Choose how it is kept:
   **open** (the default: it gets its own `/etc/nixos`, and its owner may change it),
   **sealed** (only the fleet changes it) or **local** (installed once, then on its own); see
   [open](keep-open-machines.md), [sealed](run-a-sealed-fleet.md), [local](install-a-local-machine.md).
   It becomes a folder, `hosts/managed/<name>/` or `hosts/local/<name>/`, with a `host.json`
   (`{}` means the fleet defaults), a `configuration.nix` and a `hardware-configuration.nix`:
   its own NixOS settings go in `configuration.nix`. `fleet set` changes its other settings, picking
   each from the valid values; see
   [its settings](../reference/fleet-repo.md#settings). `fleet remove` takes it out.
2. With git, run `git add -A`: flakes ignore untracked files. jj adds them when any jj command runs (`jj st`).

That is all. `fleet install` (or `fleet image`) records the machine's public identity
(`hosts/managed/front-desk/identity.json`) and re-encrypts the secrets to it, then records the
hardware report (`facter.json`) and install facts (`install.json`). The disk to erase is the
largest internal one in that report: set `disk.device` only if two disks tie, or you
want a specific one (a `/dev/disk/by-id/...` path is best).

Next: [How to install a machine remotely](install-a-machine.md), or
[with a USB stick](install-bare-metal-with-a-usb-stick.md).
