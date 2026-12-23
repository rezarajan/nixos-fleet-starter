# How to keep open machines

*How-to: machines that behave alike and get the fleet's updates, while each one's owner
changes it like any NixOS machine: personal laptops, development machines, a family's PCs.*

How it works, with each step drawn out: [how machines are kept](../explanation/how-machines-are-kept.md).

An open machine (`"sealed": false`, the default) gets its own `/etc/nixos` when it is
installed. Its owner changes `configuration.nix` there and runs `sudo nixos-rebuild switch`,
with no repo and no git. `fleet deploy` sends only the fleet's part (people, Wi-Fi, access,
`shared/`, the template's version) and leaves the owner's files as they are.

## The files

In the fleet repo, and the same on the machine:

```
hosts/managed/laptop/                 /etc/nixos/ on the machine
  host.json                           (kept in the repo: fleet/host.json on the machine)
  configuration.nix                   configuration.nix       the owner's
  hardware-configuration.nix          hardware-configuration.nix   the owner's
  facter.json                         facter.json             its hardware
  any file of its own                 any file of its own
                                      flake.nix, flake.lock   the fleet's: do not edit
                                      fleet/                  the fleet's: site, people, secrets (encrypted)
```

The machine's `/etc/nixos` names only the fleet template (`github:rezarajan/nixos-fleet-starter`,
at the version in the repo's `flake.lock`), never the fleet repo, and holds no other machine.
It builds exactly the system the repo builds for it.

## Add one

```bash
fleet add                      # name: laptop, kind: open
fleet install laptop           # or fleet image laptop
git add -A && git commit -m "laptop"
```

## On the machine: change it

```bash
sudoedit /etc/nixos/configuration.nix   # e.g. environment.systemPackages = [ pkgs.gimp ];
sudo nixos-rebuild switch
```

Everything a NixOS machine does works: `nixos-rebuild boot`, `--rollback`, more files
imported from `configuration.nix`. Leave `flake.nix`, `flake.lock` and `fleet/` alone: the
next deploy replaces them.

## From the fleet: deploy

```bash
fleet deploy laptop            # or fleet deploy: every installed machine
```

It sends the fleet's part to the machine, builds there with the owner's `configuration.nix`
(the one in `/etc/nixos`, not the repo's copy), and switches only if that built. If the build
fails, nothing on the machine changed, and the build's error is shown. A machine reachable only
another way: `fleet deploy laptop --via ssh:admin@192.168.1.20`.

## Bring its changes into the repo

The repo is the source of truth, so a reinstall gets the owner's work back. Copy it in from
time to time:

```bash
fleet fetch laptop             # /etc/nixos's own files into hosts/managed/laptop/
git diff                       # review: they are the owner's
git commit -am "laptop: from the machine"
```

A file deleted on the machine stays in the repo: delete it there too. Changes you make to
the machine's own files in the repo reach it only when it has none of its own (a new file),
or after a reinstall: send the owner the change, or have them pull it.

## After a hardware change

On the machine:
```bash
sudo fleet-hardware            # records /etc/nixos/facter.json again
sudo nixos-rebuild switch
```
then `fleet fetch laptop` to keep the repo's copy. Or from the repo: `fleet hardware laptop`
records it in both places at once.

## An admin who keeps the repo on the machine

On their own machine, an admin can build from a clone of the fleet repo instead:

```bash
git clone <your fleet repo> ~/fleet
sudo mv /etc/nixos /etc/nixos.fleet
sudo ln -s ~/fleet /etc/nixos
sudo nixos-rebuild switch --flake /etc/nixos#$(hostname)
```

Changes are then made in `~/fleet/hosts/managed/<name>/` and pushed like any other.
`sudo fleet-hardware` writes into the clone, and `fleet deploy` refuses this machine
(`/etc/nixos` is a link): pull the repo and rebuild instead.

## Seal it later

`fleet set` › the machine › `sealed` › `true`, then `fleet fetch` first if the machine has
changes you want, and deploy. Its `/etc/nixos` is no longer read.
