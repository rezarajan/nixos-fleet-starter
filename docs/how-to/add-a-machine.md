# How to add a machine

*How-to: give a new machine a place in your fleet repo before installing it.*

## Before you start

The fleet must be set up once, before its first machine
([tutorial](../tutorials/your-first-fleet.md)):

| Needed | Where | Without it |
| --- | --- | --- |
| `SOPS_AGE_KEY_FILE` | your shell: the path of your age key (`age-keygen -o <path>` makes one) | `fleet: set SOPS_AGE_KEY_FILE ...` |
| `secrets.admins` | `site.nix`: `age-keygen -y "$SOPS_AGE_KEY_FILE"` | `fleet: set secrets.admins in site.nix` |
| `access.tailcat.region` | `site.nix` (`tailcat genkey --region=list`), or `access.tailcat.provisioning = false` | the build names the setting |
| `tailscale-auth-key` | `set-secret value tailscale-auth-key` | the build names the secret |
| `wifi-<network>`, per network in `wifi` | `set-secret value wifi-<network>` | the build names the secret |

## Steps

1. Add it to `hosts.nix`. The name is its hostname and its tailnet name:
   ```nix
   {
     front-desk = { };      # { } means the fleet defaults
   }
   ```
   Put per-machine settings inside the braces, for example
   `{ machine.disk.encrypt = false; }`. See
   [per-machine options](../reference/fleet-repo.md#per-machine-options).
2. With git, run `git add -A`: flakes ignore untracked files. jj tracks them by itself.

That is all. `fleet install` (or `fleet image`) records the machine's public identity
(`hosts/front-desk/identity.json`) and re-encrypts the secrets to it, then records the
hardware report (`facter.json`) and install facts (`install.json`). The disk to erase is the
largest internal one in that report: set `machine.disk.device` only if two disks tie, or you
want a specific one (a `/dev/disk/by-id/...` path is best).

Next: [How to install a machine remotely](install-a-machine.md), or
[with a USB stick](install-bare-metal-with-a-usb-stick.md).
