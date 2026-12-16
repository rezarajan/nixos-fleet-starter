# How to install bare metal with a USB stick

*How-to: install a physical PC (or any machine with nothing to connect to) by booting it once
from a USB stick, then finishing from your laptop.*

The stick holds the fleet installer and the machine's derived identity. When the machine boots
from it, it comes up as `<host>` on your tailnet and on its own Tailcat address, so
`fleet install <host>` can find it with no `--via`.

> **Status:** tested on a UEFI virtual machine; not yet on real hardware ([#1](https://github.com/rezarajan/nixos-fleet-starter/issues/1)).

## Before you start

- The machine is in `hosts.nix` ([How to add a machine](add-a-machine.md)).
- `secrets.admins`, `access.tailcat.region` and `access.tailcat.allowedClients` are set in
  `site.nix`, and `tailscale-auth-key` is stored
  ([tutorial](../tutorials/your-first-fleet.md)).
- A USB stick of 2 GB or more. **It is overwritten.**
- The machine can get to the internet over a wired network (DHCP).

## Steps

1. Make the image. It is a Limine boot image (one FAT32 partition, UEFI and legacy BIOS) of
   the fleet installer, with this host's identity added when the file is written. The
   identity is never in the Nix store.
   ```bash
   fleet image front-desk --out front-desk.img
   ```
2. Write it to the stick. Check the device name first, because `dd` erases whatever you name:
   ```bash
   lsblk
   sudo dd if=front-desk.img of=/dev/sdX bs=4M conv=fsync status=progress
   ```
3. Delete `front-desk.img`. It holds the machine's keys, so keep the stick safe too.
4. At the machine: turn **Secure Boot off**, plug in the stick and the network cable, and
   boot from the stick. Pick it once in the boot menu, or put it **after** the internal
   disk in the boot order. A blank disk is skipped, so the machine falls through to the stick.
5. Wait a minute or two. The machine joins your tailnet as `front-desk` (it decrypts the auth
   key with its derived identity) and starts serving its Tailcat address.
6. From your laptop:
   ```bash
   fleet install front-desk
   ```
   `fleet` sees it is already running the fleet installer and skips the kexec switch. The rest
   is the same as [a remote install](install-a-machine.md).
7. When it reboots into the new system, remove the stick. If the machine boots the stick
   again, `fleet` warns you: remove it, or put the internal disk first in the boot order.

## If nothing answers

- Check that the machine has a network link and that Secure Boot is off.
- Compute its address and try it directly: `fleet connect front-desk`. See
  [Reach a machine not on your tailnet](reach-a-machine-not-on-your-tailnet.md).
- If the machine already has a shell but you cannot reach it, use `fleet bootstrap` instead
  of a stick.
