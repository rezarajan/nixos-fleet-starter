# How to install a local machine

*How-to: a NixOS machine set up the fleet's way (its people, Wi-Fi, desktop and disks), then
handed over for good: a machine you give away, a one-off build, a test box.*

How it works, with each step drawn out: [how machines are kept](../explanation/how-machines-are-kept.md).

A local machine is installed by `fleet install` (or from a `fleet image` stick) with its own
`/etc/nixos`, then never deployed again: `fleet deploy` refuses it. From then on it is a
plain NixOS machine whose owner runs `sudo nixos-rebuild switch`.

## The files

```
hosts/local/kiosk/
  host.json                    its settings (sealed does not apply)
  configuration.nix            its NixOS settings, before it leaves
  hardware-configuration.nix
  facter.json, install.json, identity.json   recorded by fleet install
```

## Install it

```bash
fleet add                      # name: kiosk, kind: local
fleet set                      # anything it needs before it leaves
fleet install kiosk            # or: fleet image kiosk --out kiosk.img
```

The machine's `/etc/nixos` is made from its folder, as for an [open
machine](keep-open-machines.md). It still names the fleet template as its flake input, so
`nix flake update` on the machine gets the template's updates, and the people, Wi-Fi and
secrets it was given stay as they were.

## Afterwards

Keep the folder to install the same machine again, or delete it (`fleet remove`). Its keys
were derived from the fleet seed: if the machine leaves for good, remove it from your tailnet,
and change any password or Wi-Fi key it was given.

To bring a local machine back under the fleet: move its folder to `hosts/managed/`,
`fleet fetch` its own files (or copy them), and deploy it.
