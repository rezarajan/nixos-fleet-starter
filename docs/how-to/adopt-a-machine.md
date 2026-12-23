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

1. Add it (`fleet add`, name `existing-pc`: sealed or open), then describe the existing install
   in its folder, `hosts/managed/existing-pc/`:
   - `host.json`: keep its disks:
     ```json
     { "disk": { "manage": false } }
     ```
   - `hardware-configuration.nix`: replace it with the machine's own, from its `/etc/nixos/`
     (its file systems are in it).
   - `configuration.nix`: its existing `stateVersion` and boot loader:
     ```nix
     { ... }:
     {
       imports = [ ./hardware-configuration.nix ];
       system.stateVersion = "24.11";        # copy the machine's existing value
       boot.loader.grub.enable = true;       # copy its boot loader settings
       boot.loader.grub.device = "/dev/vda";
     }
     ```
   - `facter.json`: its hardware report (run `nixos-facter` on the machine). The fleet uses it
     automatically.

   (In a repo of the first layout, the same goes in `hosts/existing-pc/default.nix`, with
   `fleet.disk.manage = false;`.)
2. Adopt it:
   ```bash
   fleet adopt existing-pc --via tailscale:old-name
   ```
   `fleet` puts the machine's derived identity key in `/etc/ssh` (an existing key is kept as
   `*.pre-fleet`), copies the system, and activates it with `test`, which doesn't change the
   boot default. It then checks that every access path works, and only then makes the change
   permanent and removes the provisioning access. An open machine then gets the fleet's
   `/etc/nixos`; the one it had is kept as `/etc/nixos.before-fleet`.
3. If it stops before "making it permanent", **reboot the machine to undo everything.**
