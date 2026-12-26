# How to install bare metal with a USB stick

*How-to: install a physical PC (or any machine with nothing to connect to) by booting it once
from a USB stick, then finishing from your laptop.*

The stick holds a [small system that runs in memory](../explanation/maintenance-mode.md) and the
machine's derived identity. When the machine boots
from it, it comes up as `<host>` on your tailnet and on its own Tailcat address, so
`fleet install <host>` can find it with no `--via`.

> **Status:** tested on virtual machines (UEFI; on legacy BIOS only as far as maintenance mode); not yet on real hardware ([#1](https://github.com/rezarajan/nixos-fleet-starter/issues/1)).

## Before you start

- The machine is in the fleet: `fleet add` ([How to add a machine](add-a-machine.md)).
- `SOPS_AGE_KEY_FILE` points at your age key, `secrets.admins` and `access.tailcat.region` are set in
  `site.json`, and `tailscale-oauth-secret` is stored
  ([tutorial](../tutorials/your-first-fleet.md)).
- A USB stick of 512 MB or more (4 GB with the `drivers` extension). **It is overwritten.**
- The machine can get to the internet, over **one** of:
  - a wired network (DHCP), or
  - a Wi-Fi network (WPA2/WPA3-Personal) declared in `site.json`, with its passphrase stored.
    See [Machines on Wi-Fi only](#machines-on-wi-fi-only) below.

## Steps

1. Make the image. It is a Limine boot image (one FAT32 partition, UEFI and legacy BIOS) of
   maintenance mode, with this host's identity added when the file is written. The
   identity is never in the Nix store.
   ```bash
   fleet image front-desk --out ~/front-desk.img
   ```
   Guided: the `image` journey asks the machine and where to write the file (`usb` does
   steps 1 to 6 for you, writing the stick through `sudo`). Keep the image outside the fleet
   repo: it holds the machine's keys, and git would take it in.
2. Write it to the stick. Check the device name first, because `dd` erases whatever you name:
   ```bash
   lsblk
   sudo dd if=~/front-desk.img of=/dev/sdX bs=4M conv=fsync status=progress
   ```
3. Delete `~/front-desk.img`. It holds the machine's keys, so keep the stick safe too.
4. At the machine: turn **Secure Boot off**, plug in the stick (and the network cable, if it
   has one), and boot from the stick. Pick it once in the boot menu, or put it **after** the
   internal disk in the boot order. A blank disk is skipped, so the machine falls through to the stick.
5. Wait some seconds. Its screen says `MAINTENANCE MODE`, with its network, addresses and hardware,
   and `Tailnet online` once it has joined your tailnet as `front-desk`. Nothing on its disk has
   been touched, and the stick is not needed any more: the system is in memory.
6. From your laptop:
   ```bash
   fleet install front-desk
   ```
   `fleet` sees it is in maintenance mode already and skips the kexec switch. The rest
   is the same as [a remote install](install-a-machine.md).
7. Remove the stick when you like. An image installs its machine once: started again, it starts the
   machine's disk, or says `IS INSTALLED ALREADY` and stays off the network. (To install the
   machine anew: make a new image, or pick "Install again" in the stick's boot menu.)

## Make the stick on another machine

Any machine with Nix can make the stick, a fleet machine included, while it acts for an
admin: it needs a copy of the fleet repo and your age key, because the stick carries the new
machine's identity, derived from the fleet seed. Bring the repo's changes back before you
install: they hold that identity ([the sequence](../explanation/how-machines-are-kept.md#making-a-usb-stick-on-another-machine)).

1. Copy the repo and your age key to it (here, a machine reached as `admin@other`):
   ```bash
   scp -rq ~/my-fleet admin@other:my-fleet
   scp -q "$SOPS_AGE_KEY_FILE" admin@other:.age-key && ssh admin@other chmod 600 .age-key
   ```
2. On it, add the machine if it is new, and make the image:
   ```bash
   cd ~/my-fleet && export SOPS_AGE_KEY_FILE=~/.age-key
   nix run . -- add host=front-desk kind=open encrypt=yes --yes   # or: nix run . -- add
   nix run . -- image front-desk --out ~/front-desk.img
   git add -A && git commit -qm "front-desk, image made"
   ```
3. Back on your laptop: take the changes and the image, then remove the key and the image
   from the other machine:
   ```bash
   cd ~/my-fleet && git pull -q admin@other:my-fleet main
   scp -q admin@other:front-desk.img .
   ssh admin@other 'shred -u .age-key front-desk.img'
   ```
4. Go on with step 2 above (write it to the stick).

Your age key decrypts every secret, the fleet seed included: if you would rather it never
left your laptop, make the image there.

## Many machines, one image

`fleet image --any --out any.img` writes an image that is for no machine in particular. Start any
number of machines from it; each shows up in your tailnet as `maintenance-<id>`:
```bash
fleet machines                                              # what waits, with its hardware
fleet add                                                   # give one a name and its settings
fleet install front-desk --via tailscale:maintenance-1a2b3c4d
```
It becomes `front-desk`, as the same tailnet device. (For ARM machines: `--system aarch64-linux`.)

## A network boot, or other hardware

- `fleet image front-desk --format pxe --out <folder>` writes a kernel, two initrds and an iPXE script
  instead. Serve the folder over HTTP to that machine only: `identity.img` holds its keys.
- An image has the drivers of common hardware. `fleet set` a machine's `installer.extensions` for more
  (`fleet factory` lists them), or `installer.kernelParams`, for example `ip=...` where there is no DHCP.

## Machines on Wi-Fi only

The stick joins Wi-Fi by itself: nobody types a password at the machine. Before step 1:

1. `fleet wifi-add`. The name (`office`) is yours; the SSID is the network's name as a phone
   shows it. It asks whether the network is hidden, then for the passphrase, which is
   encrypted to the admins and every machine.
2. (By hand instead: `wifi.office.ssid` in `site.json`, then `set-secret value wifi-office`.)
3. Continue with step 1. If a network has no passphrase, the build stops and names it.

The image has the passphrases of its machine's networks. It joins the network, then your tailnet. The installed system joins the same networks at every boot
(NetworkManager system profiles, before anyone logs in), so it stays reachable after the
reboot and from then on. A machine can join other networks, or none, with its own `wifi` in
its `host.json` ([reference](../reference/fleet-repo.md#settings)).

Changed a network or its passphrase? Make a new stick (`fleet image`) for machines not yet
installed; installed machines get it with `fleet deploy`. Each machine knows only the
passphrase it was last given, so when the router's passphrase changes, any machine that
has not got the new one (`set-secret`, then `fleet deploy`) loses its connection until
someone plugs in a cable. Deploy the new passphrase, then change the router straight after.

Not covered: 802.1X (enterprise) Wi-Fi, and captive portals. For those, plug the machine into
a phone with USB tethering for the install: the installer sees it as a wired network.

## If nothing answers

- Check that the machine has a network link and that Secure Boot is off.
- On Wi-Fi: check the SSID is spelled exactly as broadcast, and that the network is
  WPA2/WPA3-Personal. The
  machine's screen shows its network and the last messages. For a shell, choose "with a root shell"
  in the stick's boot menu and press Alt+F2: `iwctl station list` and `iwctl known-networks list`
  show what it sees and tried. To get going by hand: `iwctl station wlan0 connect "<SSID>"`.
  The installed system still needs the network in `site.json`.
- The screen says there is no network card that the image has a driver for: add the `drivers`
  extension to the machine's `installer.extensions` and make the image again.
- Compute its address and try it directly: `fleet connect front-desk`. See
  [Reach a machine not on your tailnet](reach-a-machine-not-on-your-tailnet.md).
- If the machine already has a shell but you cannot reach it, use `fleet bootstrap` instead
  of a stick.
