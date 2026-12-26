# How remote provisioning keeps its connection

*Explanation: why `fleet install` and `fleet adopt` work the way they do.*

## The problem

Reinstalling a computer you can only reach over the network is like changing the engine of a
car while talking to the driver on the phone. The phone call has to survive the engine
change. A reinstall changes the "engine" twice:

1. **The current system** (whatever the machine runs today) hands over to
2. **[maintenance mode](maintenance-mode.md)**, a small system that runs entirely in memory so the
   disk can be wiped, which hands over to
3. **the new system**, installed from your fleet repo.

Each of these is a different operating system. Normally each comes up with a *new* network
identity, so a connection made to the first one leads nowhere once the second is running.
Tools like nixos-anywhere assume you can reach the machine on its local network after the
switch. For a machine across town, behind someone else's router, you can't.

## The idea: the machine keeps its identity

Instead of finding the machine again after each switch, `fleet` makes sure it **never
changes who it is** on the network. Before each handover, the parts that make up its network
identity are carried over to the next system:

| Identity | What it is | Why it matters |
| --- | --- | --- |
| Tailscale state | The machine's membership in your tailnet (its node key) | Maintenance mode and the new system come back as the *same tailnet device*, with the same name and IP |
| Identity key | The machine's SSH host key. Its *age recipient* (the public form sops encrypts to) is in the machine's `identity.json` | Lets the machine decrypt the fleet's secrets, such as Wi-Fi passphrases and passwords |
| Tailcat key | The key behind the machine's Tailcat address | Gives the machine the *same Tailcat address* in every stage: a second, independent way in |
| Provisioning SSH key | The key `fleet` logs in with through Tailcat | Lets only `fleet` use that second way in |

So whichever route you used to reach the machine (its tailnet name, or its Tailcat address)
still works after each switch.

## Where the keys come from: the fleet seed

None of these keys is made per machine and stored. They are **derived** from one secret, the
**fleet seed** in `secrets/fleet.yaml`, which only the admins can decrypt (never a machine).
Each key is an HMAC-SHA256 of the seed with a label like `fleet/v1/<purpose>/<host>/<generation>`.
Same seed, same host name and same generation always give the same key. That has three effects:

- **`fleet` can always compute how to reach a machine**: its tailnet name, then its Tailcat
  address (`fleet address <host>`, worked out offline in an empty network namespace, so
  nothing is announced).
- **Nothing per machine is stored**, except the *public* identity in each machine's `identity.json`.
- **The keys exist only in a RAM folder for one command.** `fleet` derives them, uses them,
  and deletes them.

To change a key on purpose, bump `identity.generation` or `access.tailcat.generation`
and reinstall. The Tailcat address also contains a fixed relay region
(`access.tailcat.region`), so it never changes by itself.

## Getting the first connection

The only manual step is the **first mile**: a way for `fleet` to find the machine at all.

| Situation | What you do |
| --- | --- |
| Bare metal, or nothing to connect to | `fleet image <host> --out file`, write it to a USB stick, boot the machine from it once. [How-to](../how-to/install-bare-metal-with-a-usb-stick.md) |
| The machine is on your tailnet, or reachable by SSH | Nothing, or `--via <route>` |
| The machine has a shell but no route to you | Paste the command from `fleet bootstrap <host>`. [How-to](../how-to/reach-a-machine-not-on-your-tailnet.md) |

The stick is the same maintenance mode, started from a Limine boot image (one FAT32
partition, UEFI and legacy BIOS). The host's identity is added to the file when `fleet image`
writes it (as an extra *initrd*, the small archive of files the kernel loads at boot), so it is
never in the Nix store. The stick joins the tailnet as `<host>` and serves the host's own
Tailcat address. Then `fleet install <host>` finds it.

## The sequence

```mermaid
sequenceDiagram
    autonumber
    actor You as You (fleet on your laptop)
    participant Net as Tailnet / Tailcat
    participant PC as The machine
    participant Inst as Maintenance mode (in RAM)

    Note over You: fleet install front-desk<br/>Sync: seed, identity.json, re-encrypt.<br/>Derive the host's keys into a RAM folder.
    alt Bare metal
        You->>PC: fleet image writes a USB stick, someone boots the machine from it
        Note over PC,Inst: the stick is maintenance mode already
        PC->>Net: join the tailnet as front-desk and serve its derived Tailcat address
    else Machine already reachable
        Note over You,PC: optional --via route
    end
    You->>Net: connect, trying --via, then the tailnet name, then the Tailcat address
    Net->>PC: SSH as root

    alt not in maintenance mode (no /etc/fleet-installer)
        You->>PC: carry identity to /root/.fleet-carry:<br/>Tailscale state, identity key, Tailcat key
        PC->>Net: start Tailcat with the derived key (second way in)
        You->>PC: upload maintenance mode and switch with kexec
        Note over PC,Inst: kexec swaps the running kernel without a reboot.<br/>The carry folder rides along as one more initrd.
        PC--xNet: current system gone (connection drops)
        Inst->>Inst: restore identity from the initrd
        Inst->>Net: rejoin as the SAME tailnet node and serve the SAME Tailcat address
        You->>Net: reconnect: same name, so it just works
    end

    You->>Inst: record hardware: hosts/front-desk/facter.json
    You->>Inst: record install facts: install.json (stateVersion, boot loader)
    Note over You: Build the system and the disk script locally
    You->>Inst: the plan (disk scripts, list of store paths), then what no binary cache has
    Inst->>Inst: partition, fetch, install, Tailscale state and Tailcat key onto the new disk
    Note over You,Inst: Connection lost? The machine goes on. fleet connects again,<br/>asks how far it is, and sends only what is missing.
    Inst->>Inst: reboot
    Inst--xNet: maintenance mode gone

    PC->>Net: new system: same tailnet node, now named front-desk, same Tailcat address
    You->>Net: reconnect via front-desk (or Tailcat)

    rect rgba(127,127,127,0.12)
    Note over You,PC: Verification: each access path in access.* is tried on its own
    You->>PC: Tailscale SSH as the deploy user, sudo works?
    You->>PC: OpenSSH reachable? (if enabled)
    You->>PC: in-person only: login screen up?
    end

    alt every enabled path works
        You->>PC: stop the provisioning Tailcat and delete its key
        You->>You: delete the RAM folder
        Note over PC: End state: exactly what access.* says
    else a path fails
        Note over You,PC: Tailcat stays up so you can get in and fix it (fleet connect front-desk)
    end
```

If the machine boots the stick again after the install, it does not come up as a second device: the
image knows that it is done ([maintenance mode](maintenance-mode.md#an-image-installs-once)).

## Why each piece is there

**Why kexec instead of rebooting into an installer?** Rebooting needs someone to pick a boot
device, or a network boot server. kexec loads the installer's kernel from the running system,
so nobody has to be at the machine. (The USB stick is the one case where someone is, once.)

**Why its own maintenance mode, even from a stock NixOS installer?** Because it carries the
machine's identity across the switch, and because it can finish an install without the computer that
started it. The switch is skipped only if the machine is in it already (`/etc/fleet-installer`).

**Why carry the Tailscale state, when there is an auth key?** The auth key works, but a
machine that joins with it is a *new* device: it gets a new IP, and possibly a name like
`nixos-1` because the old device still holds `nixos`. Carrying the state means there is never
a second device, never a stale entry in the admin console, and the connection `fleet` is using
keeps resolving. The auth key is the fallback for when the state is missing (a stick, or a
machine that was not on the tailnet before) or rejected.

**What if an image is started twice before the install?** Its memory is gone, so it would join as
a new device each time. Instead, its Tailscale machine key is made from a secret (derived from the
fleet seed) and the hardware's own ID: the same machine is the same device, from a stick or by kexec.

**Why a second way in at all?** Tailscale can fail for reasons that have nothing to do with
the machine: an auth key expired, a policy changed, the coordination server is unreachable.
A machine in the middle of a reinstall that loses its only connection is stuck in
maintenance mode until someone power-cycles it. Tailcat uses Tailscale's data plane (WireGuard, NAT
traversal) without its control plane, so it keeps working when the tailnet does not.

**Why is the Tailcat access removed afterwards?** Every way into a machine is something an
attacker could use. The provisioning key sits on the machine only while it is being
provisioned. Once your real access paths are verified it is deleted, and the service that used
it has nothing left to start with. If you want a permanent spare, that is the separate,
opt-in `access.tailcat.fallback`, which stays dormant until every other path has failed.

**Why verify before cleaning up?** Removing the spare way in before knowing the main one
works is how machines get locked out. `fleet` checks each enabled path from your laptop on
its own, with no fallback, and only then removes the provisioning access.

**Why is so much of this plain Nix?** What can be declared is declared: sops's config is
built by Nix and passed as `SOPS_CONFIG` (no `.sops.yaml` in the repo), a missing secret
fails the build (sops-nix), the images are Nix derivations, and the
connection helper is a Nix package. What is left imperative is only the part that cannot be
declared: talking to machines, decrypting the seed, and writing the stick.

## Adopting instead of installing

`fleet adopt` follows the same pattern without maintenance mode: put the identity key and the
Tailcat key on the machine, activate the new configuration with `test` (a reboot undoes
it), verify, then make it permanent with `switch` and clean up. The activation runs detached
from the SSH session. That matters because Tailscale SSH runs *inside* the Tailscale
service: restarting Tailscale during activation would otherwise kill the session that is
doing the activating, halfway through.

## What is tested

In virtual machines, by `nix build .#image-test`: installs from an image and by kexec, over a tailnet,
with the connection cut, `fleet` killed, the power gone in the middle (with an encrypted disk), and the
image started again afterwards. Each ends as the same tailnet device. What is still to be tested, real
hardware first of all, is in the [README](../../README.md). Progress:
[#1](https://github.com/rezarajan/nixos-fleet-starter/issues/1).

## Further reading

- [How to install a machine remotely](../how-to/install-a-machine.md)
- [How to install bare metal with a USB stick](../how-to/install-bare-metal-with-a-usb-stick.md)
- [Access settings reference](../reference/access.md)
- [Security model](security.md)
