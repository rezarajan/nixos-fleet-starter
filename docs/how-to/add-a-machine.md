# How to add a machine

*How-to: give a new machine a place in your fleet repo before installing it.*

1. Add it to `hosts.nix`. The name is its hostname and its tailnet name:
   ```nix
   {
     front-desk = { };      # { } means the fleet defaults
   }
   ```
   Put per-machine settings inside the braces, for example
   `{ machine.disk.encrypt = false; }`. See
   [per-machine options](../reference/fleet-repo.md#per-machine-options).
2. Sync the fleet:
   ```bash
   fleet sync
   ```
   This derives the machine's public identity into `hosts/front-desk/identity.json`,
   regenerates `.sops.yaml`, and re-encrypts the secrets. (`fleet install` does it for you, so
   this step is only needed if you want to check it first.)
3. Make sure the new files are tracked. jj does this by itself. With git, run `git add -A`,
   because flakes ignore untracked files. `fleet` also adds the files it writes.

There is nothing else to do by hand. The hardware report (`hosts/front-desk/facter.json`) and
the install facts (`install.json`) are recorded by `fleet install`. The disk to erase is the
largest internal one in that report: set `machine.disk.device` only if two disks tie, or you
want a specific one (a `/dev/disk/by-id/...` path is best).

Next: [How to install a machine remotely](install-a-machine.md), or
[with a USB stick](install-bare-metal-with-a-usb-stick.md).
