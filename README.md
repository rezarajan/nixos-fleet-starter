# NixOS Fleet Starter

**Your office's workstations, declared in one repo, installed and managed from anywhere.**

KDE Plasma desktops on NixOS, set up and updated entirely over the network. Nobody needs to be at
the machine, and you don't need to be on its network. Describe your machines and people here,
and one command does the rest.

```bash
fleet image front-desk --out front-desk.img   # a USB stick for a brand-new PC
fleet install front-desk                       # from anywhere: wipe, install, verify
colmena apply                                  # later: update every machine
```

This is a **starter**: copy it to a **private** repo and make it yours. The machinery
(installer, `fleet` command, desktop setup) lives in the
[fleet template](https://github.com/rezarajan/nixos-config-for-office-workstation), which this
repo imports. You get its updates with `nix flake update fleet`.

| | |
| --- | --- |
| **Desktop** | NixOS 26.11 · KDE Plasma 6 (Wayland) · Chrome · office suite (pdfcraft, wordcraft, gridcraft) · OBS · Ghostty |
| **Reach** | Tailscale, with [Tailcat](https://tailscale.com/blog/tailcat) as a second way in while provisioning |
| **Install** | One command, over the network. Bare metal from a USB stick, or any running Linux |
| **Identity** | Every machine's keys derived from one fleet seed: nothing per machine to store or copy |
| **Disks** | btrfs, hourly snapshots of `/` and `/home`, optional encryption, Limine boot loader |
| **Hardware** | Detected per machine: drivers, GPUs (incl. Nvidia), VM guest tools, 3D in VMs |
| **People** | Defined once, the same on every machine. Passwords stored encrypted |

---

## What's in here

```
flake.nix                    imports the fleet template; you rarely touch this
site.nix                     your fleet: time zone, admins, how machines are reached, people
hosts.nix                    your machines: one line each
hosts/                       what `fleet` records about each machine (hardware, install facts)
secrets/                     encrypted secrets (`set-secret` writes them)
secrets/common.yaml.example  what the secrets look like, unencrypted
```

Everything secret is encrypted with [sops](https://github.com/getsops/sops). `.sops.yaml` is
generated for you.

## Before you start

- **Nix** with flakes enabled.
- A **[Tailscale](https://tailscale.com) tailnet**, and in its access policy an `ssh` rule
  that lets you in to your machines' tag as `root` and `admin` with `"action": "accept"`.
- **A private repo for your copy.** Your fleet's names, keys and (encrypted) secrets belong
  there, not in public.

## Quick start

### 1. Make it yours

```bash
nix flake new -t github:rezarajan/nixos-config-for-office-workstation my-fleet
cd my-fleet && git init && git add -A      # or: jj git init
nix develop                                # fleet, set-secret, colmena, sops, tailcat
```
Or click **Use this template** on GitHub, make it private, and clone it.

### 2. Describe your fleet in `site.nix`

| Set | How to get it |
| --- | --- |
| `timeZone` | e.g. `"Europe/London"` |
| `secrets.admins` | your age key: `age-keygen -o ~/.config/sops/age/keys.txt`, then `age-keygen -y ~/.config/sops/age/keys.txt` |
| `users.admin.sshKeys` | your SSH public key (`~/.ssh/id_ed25519.pub`) |
| `access.tailcat.region` | a relay region near your machines: `tailcat genkey --region=list` |
| `access.tailcat.allowedClients` | your Tailcat client key: `fleet tailcat-client` |
| `users` | one entry per person |

### 3. Create the secrets

```bash
fleet sync                                  # creates the fleet seed and .sops.yaml
set-secret value tailscale-auth-key         # Tailscale admin > Settings > Keys: reusable, pre-approved, tagged
set-secret password alice                   # once per person who logs in with a password
```

### 4. Add a machine

One line in `hosts.nix`:
```nix
{
  front-desk = { };                              # fleet defaults
  meeting-room = { machine.disk.encrypt = false; };
}
```

### 5. Install it

**A brand-new PC (bare metal):**
```bash
fleet image front-desk --out front-desk.img
sudo dd if=front-desk.img of=/dev/sdX bs=4M conv=fsync status=progress
```
At the PC: turn Secure Boot off, plug in the stick and a network cable, and boot the stick
once. It appears on your tailnet as `front-desk`. Then, from anywhere:
```bash
fleet install front-desk
```

**A PC that already runs Linux and is on your tailnet:**
```bash
fleet install front-desk --via tailscale:its-current-name
```

`fleet` records the PC's hardware, picks its disk, installs, checks that you can still get in,
and only then removes the temporary access it used. Commit what it recorded in `hosts/`.

### 6. Day to day

```bash
colmena apply                    # deploy changes to every machine
nix flake update && colmena apply  # update everything
fleet connect front-desk         # a shell on a machine
```

## How a remote install stays connected

```mermaid
sequenceDiagram
    actor You as You (fleet)
    participant Net as Tailnet / Tailcat
    participant PC as The PC
    You->>PC: connect (tailnet name, then its Tailcat address)
    You->>PC: switch to the fleet installer, keeping its identity
    PC->>Net: back as the same device, same addresses
    You->>PC: record hardware, partition, install
    PC->>Net: reboots into the new system, same device
    You->>PC: verify access, then remove the temporary access
```

## Learn more

The full documentation lives with the template:

| | |
| --- | --- |
| **Tutorial** | [Your first fleet](https://github.com/rezarajan/nixos-config-for-office-workstation/blob/main/docs/tutorials/your-first-fleet.md) |
| **How-to** | [Install bare metal with a USB stick](https://github.com/rezarajan/nixos-config-for-office-workstation/blob/main/docs/how-to/install-bare-metal-with-a-usb-stick.md) · [Adopt an existing NixOS install](https://github.com/rezarajan/nixos-config-for-office-workstation/blob/main/docs/how-to/adopt-a-machine.md) · [Recover when provisioning stops](https://github.com/rezarajan/nixos-config-for-office-workstation/blob/main/docs/how-to/recover-from-a-failed-run.md) · [Day to day](https://github.com/rezarajan/nixos-config-for-office-workstation/blob/main/docs/how-to/day-to-day.md) |
| **Reference** | [The `fleet` command](https://github.com/rezarajan/nixos-config-for-office-workstation/blob/main/docs/reference/fleet-cli.md) · [Access settings](https://github.com/rezarajan/nixos-config-for-office-workstation/blob/main/docs/reference/access.md) · [Repo and machine settings](https://github.com/rezarajan/nixos-config-for-office-workstation/blob/main/docs/reference/fleet-repo.md) |
| **Explanation** | [How remote provisioning keeps its connection](https://github.com/rezarajan/nixos-config-for-office-workstation/blob/main/docs/explanation/remote-provisioning.md) · [Security model](https://github.com/rezarajan/nixos-config-for-office-workstation/blob/main/docs/explanation/security.md) |
