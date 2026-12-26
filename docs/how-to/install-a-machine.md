# How to install a machine remotely

*How-to: wipe a machine you can reach over the network and install it from your fleet repo.*

Use this for a new machine, or to make an existing one **clean**: everything on its disk is
erased. To keep the disk, see [How to adopt an existing NixOS install](adopt-a-machine.md).

`fleet install <host>` is one command. The only thing you may need to do by hand is get a
first connection. If the machine has no system yet, or you cannot reach it, use
[a USB stick](install-bare-metal-with-a-usb-stick.md).

## Before you start

- The machine is in the fleet: `fleet add` ([How to add a machine](add-a-machine.md)).
- You can reach it in one of these ways:
  - It is on your tailnet already (any Linux with Tailscale SSH, or a stock NixOS installer).
  - You can SSH to it: `--via ssh:root@192.0.2.10`.
  - It booted from a [USB stick](install-bare-metal-with-a-usb-stick.md), so it is already
    `<host>` on your tailnet and on its own Tailcat address.
  - Someone ran [the bootstrap command](reach-a-machine-not-on-your-tailnet.md) on it.
- Your tailnet policy lets you in to it as `root` with Tailscale SSH, with `"action": "accept"`.
  With `"check"`, every connection waits for you to approve it in a browser, which looks like
  a hang.
- If it will be reached only remotely, it must not wait for a disk passphrase at boot:
  `"disk": { "encrypt": false }` (VMs), or plan to enroll the TPM afterwards (physical PCs).

## Steps

1. Open the dev shell in your fleet repo:
   ```bash
   nix develop
   ```
2. Start the install:
   ```bash
   fleet install front-desk
   ```
   `--via` is optional. `fleet` tries the machine's tailnet name, then its derived Tailcat
   address (see `fleet address front-desk`). Add `--via tailscale:old-name` if the machine is
   still on the tailnet under another name. `fleet` waits up to 30 minutes for it to answer
   (`--wait <seconds>` to change that).
   Type the host name when asked. That is your last chance to stop before the disk is erased.
   If its disk is encrypted (the default), `fleet` then asks for the disk passphrase, twice.
   You type it at the console on the first boot, so pick one you can type there. It is never
   stored: it goes to the installer and nowhere else. (Guided `fleet install` asks for it on
   its form instead.)
3. Wait. `fleet` prints each stage: sync, connect, switch to maintenance mode, record
   hardware, build, install, verify. A typical desktop takes 10 to 30
   minutes, mostly copying the system.
4. When it ends with **"front-desk is installed and reachable as configured"**, you're done:
   ```bash
   ssh admin@front-desk
   ```
5. Commit what `fleet` recorded: `hosts/front-desk/{facter.json,install.json,identity.json}`,
   `secrets/fleet.yaml` and `secrets/common.yaml` (re-encrypted to the new machine).

`fleet` always switches the machine into its own [maintenance mode](../explanation/maintenance-mode.md),
even from a stock NixOS installer, unless it is there already.

The machine carries the install out by itself. If your laptop sleeps or loses its network,
`fleet` connects again and goes on; if you closed it, run `fleet install front-desk` again, from
any computer with the repo: it finds out how far the machine is.

## If it stops

`fleet` keeps the provisioning Tailcat access whenever it stops after changing the machine.
See [How to recover when provisioning stops](recover-from-a-failed-run.md).

## Physical machines with disk encryption

The first boot after the install waits for the disk passphrase (the one you typed when
installing) at the console. `fleet` waits for it: the install ends once someone has typed it
and the machine answers. Then enroll the TPM so later boots unlock by themselves:
```bash
ssh admin@front-desk
sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 /dev/disk/by-partlabel/disk-main-luks
```
Legacy-BIOS machines have no TPM measurement to bind to, so they always ask for the passphrase.

## Boot loader

The default is Limine. Set `boot.loader` to `"systemd-boot"` (UEFI only) or `"grub"`
before the first install. `fleet install` records the choice in `install.json`, and the
machine keeps it: to change it, edit the setting and reinstall.
