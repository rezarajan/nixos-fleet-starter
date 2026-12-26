# Your first fleet: one VM, installed over Tailscale

*Tutorial: from nothing to a freshly installed KDE desktop VM you reach only over your tailnet.
About an hour, most of it waiting.*

You will create a private fleet repo, describe one machine, and install it with one command.
Along the way you'll see how the machine stays reachable while it is wiped and reinstalled.

## What you need

- A laptop with Nix (flakes enabled) and Tailscale, signed in to your tailnet.
- A **test VM** you don't mind erasing: any Linux with at least 4 GB of RAM and a 20 GB
  disk, joined to your tailnet with Tailscale SSH (`tailscale up --ssh`). We'll call its
  current tailnet name `old-vm`.
- In your tailnet policy, an `ssh` rule that lets you in to it as `root` with
  `"action": "accept"`.

## 1. Create your fleet repo

```bash
nix flake new -t github:rezarajan/nixos-fleet-starter my-fleet
cd my-fleet && nix run . -- init       # git or jj: Nix only sees files version control knows
nix develop
```
You're now in a shell with `fleet`, `set-secret`, `sops`, `colmena` and `tailcat`. (`nix run`
on its own opens the guided menu instead: `init`, then `setup`, does all of this tutorial's
setting up.)

## 2. Describe the fleet

First make an age key, anywhere you like, and point sops's standard variable at it. It is how
you, the admin, decrypt the fleet's secrets. (A hardware key works too: see
`secrets.agePlugins` in `site.json`.)
```bash
age-keygen -o <path>
export SOPS_AGE_KEY_FILE=<path>
age-keygen -y "$SOPS_AGE_KEY_FILE"     # prints your public key, age1...
```
Run `fleet setup` (it asks for the following and writes `site.json`), or set these with `fleet set`:
1. `timeZone`, for example `"Europe/London"`.
2. `secrets.admins`: your `age1...` public key.
3. Your SSH public key (`cat ~/.ssh/id_ed25519.pub`) in `users.admin.sshKeys`.
4. `access.tailcat.region`: a relay region near your machines. List them with
   `tailcat genkey --region=list`.

## 3. Set up secrets

sops's config comes from Nix (`SOPS_CONFIG`, set by `nix develop`): there is no `.sops.yaml`.
The **fleet seed** (`secrets/fleet.yaml`, random, readable only by the admins) is created the
first time `fleet` needs it. Every machine's keys, and the Tailcat key `fleet`
connects with, are derived from the seed, so there is nothing to create per machine.

Your machines join the tailnet with keys that `fleet` has Tailscale issue, one per machine. For
that it needs an OAuth client. In the Tailscale admin console:

1. *Access controls*: add `"tag:fleet": ["autogroup:admin"]` to `tagOwners`, and an `ssh` rule
   that lets you in to `tag:fleet` as `root` and `admin`
   ([both, written out](../reference/access.md#tailscale-keys)).
2. *Settings > OAuth clients*: create one with the scope `auth_keys` (write) and the tag `tag:fleet`.

Store its secret, and a password for the user:
```bash
set-secret value tailscale-oauth-secret
set-secret password user
```

## 4. Add the VM

`fleet add`, name it `vm-01`, choose `open`, and answer `no` to disk encryption (VMs have
nobody to type a passphrase). It is a folder, `hosts/managed/vm-01/`, whose `host.json` is:
```json
{ "disk": { "encrypt": false } }
```
next to its `configuration.nix` and `hardware-configuration.nix`, the same two files the VM
will have in its `/etc/nixos`.
That is all. `fleet install` records the hardware report and picks the disk (the largest
internal one) for you.

## 5. Install it

```bash
fleet install vm-01 --via tailscale:old-vm
```
Type `vm-01` to confirm. Now watch the stages:

- **Syncing**: the seed and `hosts/vm-01/identity.json` (the machine's public identity) are
  brought up to date.
- **Putting vm-01 into maintenance mode**: the VM drops off the network. For a
  minute, nothing answers. (The switch uses *kexec*: it loads the kernel of maintenance mode from the
  running system, so nobody has to press a key.)
- It's back, as the *same* tailnet device `old-vm`, now running from memory.
  That's the whole trick: [how it works](../explanation/remote-provisioning.md).
- **Recording vm-01's hardware**: saved to `hosts/vm-01/facter.json`, along with
  `hosts/vm-01/install.json`. Commit both.
- **Building**, then **Installing**: the VM does this by itself, in six numbered steps, and restarts
  into vm-01. Open its display to watch, or close your laptop: `fleet install vm-01` picks it up again.
- **Verifying**: `fleet` logs in as `admin` over Tailscale SSH, checks sudo, then removes the
  provisioning Tailcat access.

## 6. Look around

```bash
ssh admin@vm-01
snapper list                 # snapshots of /
snapper -c home list         # snapshots of /home
```
In the Tailscale admin console, the device that was `old-vm` is now `vm-01`: same device, no
leftovers. Open the VM's display to see the KDE login screen.

## Where next

- Add real machines: [How to add a machine](../how-to/add-a-machine.md). For a physical PC
  with no existing system, see
  [Install bare metal with a USB stick](../how-to/install-bare-metal-with-a-usb-stick.md).
- Change what is installed, then `fleet deploy`: [Day to day](../how-to/day-to-day.md)
- Understand the access options: [Access settings](../reference/access.md)
