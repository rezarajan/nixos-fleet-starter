# Maintenance mode and the image factory

*Explanation: what a machine runs while it is being installed, and how its image is made. The model
is [Talos Linux](https://www.talos.dev): its maintenance mode, its Image Factory, and Omni.*

## A small system, wholly in memory

A machine that starts a `fleet image`, or is switched over by `fleet install`, runs **maintenance
mode**. The boot loader puts all of it in memory: nothing is read from the stick after that, and
nothing on the disks is changed until you install. It has what an install needs (a kernel with common
drivers, networking, SSH, Tailscale, Tailcat, Nix) and no more: no desktop, no Python or Perl, no
passwords, no login prompt.

Its screen is a dashboard: the machine's name, how far the install is, its network and tailnet
addresses, its hardware, and below that the output of the install. A serial console gets the same
as lines. `fleet dashboard <host>` shows it in your terminal.

| | Size on x86-64 |
| --- | --- |
| Kernel | 15 MB |
| Base layer | 132 MB |
| A fleet's own configuration | 0.2 MB |
| Extension `wifi` | 85 MB |
| Extension `zfs` | 72 MB |
| Extension `bcachefs` | 8 MB |

(The first version of this installer was about 710 MB.) 1 GB of memory is enough for it to run.

## The machine does the work

`fleet install` hands the machine a **plan**: the scripts that partition and mount its disk, and
the list of store paths its system consists of. A small program on the machine (`installer/agent`)
carries it out in six steps:

1. **disk**: partition, format and mount;
2. **fetch**: what cache.nixos.org has, straight from there;
3. **copy**: what no cache has, from the computer that runs `fleet`, onto the new disk;
4. **install**: the boot loader and the system;
5. **handover**: the machine's Tailscale state and keys, so that it stays the same device;
6. **reboot**.

Only step 3 needs your computer. When the connection drops, `fleet` connects again, asks the machine
how far it is, and goes on. That takes no bookkeeping, because a Nix store path is either there,
whole, or not: what is left to do is the list minus what is on the disk. So you can also stop
`fleet install`, and start it later or on another computer. If the machine itself loses power halfway,
the disk still has what was copied: once it is back in maintenance mode, that is checked, what was
damaged is sent again, and the rest follows.

**Nothing is erased that you did not say.** When you confirm an install, the machine is told so, for
this boot of it only. If it starts again in between, it takes up what is on its disk, or stops and
has you confirm anew; it never formats a second time by itself. A machine that is installed already is
never erased by `fleet install` from the image that installed it, not even with `--yes`.

## The factory

Images are composed from **layers**, by Nix alone; there is no service to run.

```mermaid
flowchart TB
    base["base: the same for every fleet"] --> image
    ext["extensions: wifi, zfs, yours"] --> image
    custom["custom: settings, kernel parameters, installer.nix"] --> image
    id["identity: one machine's keys, added by fleet image"] --> image
    image["what the boot loader loads into memory"]
```

- An **extension** is a NixOS module: one of
  [`installer/extensions`](../../installer/extensions), or a file `extensions/<name>.nix` in your
  fleet repo. Its layer is what the module adds to the base; Nix works out which store paths those
  are. So a layer is built once and shared by every image that has it.
- A **schematic** is what an image is made of: architecture, extensions, kernel parameters. Its ID
  comes from its content, so machines with the same settings share one image. The
  dashboard shows it, and `fleet factory` lists each machine's.
- The **identity** is added to the file when `fleet image` writes it. It is never in the Nix store.

You choose with settings, like everything else: `installer.extensions` and `installer.kernelParams`,
for the fleet, a tag or one machine. For example, for a machine whose network card needs a
driver from outside the kernel, `extensions/my-card.nix`:

```nix
# The driver of the network card in our lab machines.
{ config, ... }:
{
  boot.extraModulePackages = [ config.boot.kernelPackages.r8125 ];
}
```

then `fleet set`, `installer.extensions`, `add my-card`. The comment at the top is what `fleet factory`
shows. An extension that changes the kernel (`zfs` does) brings a base of its own.

## An image for any machine

`fleet image --any` has no identity but a key to your tailnet. Each machine that starts it names
itself `maintenance-<id>`, after its hardware, and waits. `fleet machines` lists them;
`fleet install <host> --via tailscale:maintenance-<id>` makes one a machine of your fleet.

## An image installs once

A stick is easily left in, and a virtual machine may keep its image first in the boot order. The
image must not come up again as a second device beside the installed one. So:

- at the end of an install the machine starts its own disk (on UEFI, whatever is first in the boot
  order), and the boot menu of an image made for this machine is changed to do so from then on;
- the installed system carries the image's ID. An image that comes up again all the same (a read-only
  one, or one for any machine) finds it, says `IS INSTALLED ALREADY`, stays off the tailnet, and
  on UEFI has the firmware start the disk. After three times within two hours it stays, as the disk
  does not seem to start. On legacy BIOS it cannot do that: take the image out;
- before an install, a machine that starts its image twice is the same tailnet device both times: its
  key is made from a secret and the machine's hardware ID.

To install the machine anew, make a new image, or choose "Install again" in its boot menu.
