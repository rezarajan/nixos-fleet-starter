# How to adopt an existing NixOS install

*How-to: bring a running NixOS machine under the fleet without erasing its disk.*

Adopting replaces users, services and configuration, but keeps the disk layout, the
boot loader and every file. **It does not give you a clean machine**; for that, use
[`fleet install`](install-a-machine.md).

**Know before you start:**
- Accounts not in `site.json` are removed (their files in `/home` stay).
- Root's password is locked, and root logins over OpenSSH are turned off.
- Snapshots (`/home` and `/`) are not set up, because they need the btrfs layout
  `fleet install` creates.
- Unlike `fleet install`, `fleet adopt` does not record the hardware report. You supply
  `facter.json` and the machine's existing boot settings.

## Steps

1. Give the machine a directory `hosts/<name>/` with a `default.nix` describing the existing
   install. A directory with a `default.nix` is a machine by itself; it needs no line in
   `hosts.json`:
   ```nix
   # hosts/existing-pc/default.nix
   {
     imports = [ ./hardware-configuration.nix ];
     fleet.disk.manage = false;            # keep its disks (fleet.* : the settings of hosts.json)
     system.stateVersion = "24.11";        # copy the machine's existing value
     boot.loader.grub.enable = true;       # copy its boot loader settings
     boot.loader.grub.device = "/dev/vda";
   }
   ```
   Copy `hardware-configuration.nix`, and the `stateVersion` and boot loader settings, from the
   machine's `/etc/nixos/`. Save its hardware report as `hosts/existing-pc/facter.json`
   (run `nixos-facter` on the machine). The fleet uses it automatically.
2. Adopt it:
   ```bash
   fleet adopt existing-pc --via tailscale:old-name
   ```
   `fleet` puts the machine's derived identity key in `/etc/ssh` (an existing key is kept as
   `*.pre-fleet`), copies the system, and activates it with `test`, which doesn't change the
   boot default. It then checks that every access path works, and only then makes the change
   permanent and removes the provisioning access.
3. If it stops before "making it permanent", **reboot the machine to undo everything.**
