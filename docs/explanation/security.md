# Security model

*Explanation: what protects each way into a machine, and what the trade-offs are.*

## Ways in, by stage

| Stage | Ways in | What protects them |
| --- | --- | --- |
| Before provisioning | Whatever you already have | Your existing setup |
| Provisioning (`fleet install`/`adopt`) | Your route (Tailscale SSH or SSH), plus the machine's Tailcat server on its derived address | Tailscale: your tailnet's SSH policy. Tailcat: only the fleet's client key (derived from the seed) may open the tunnel, and the SSH server behind it accepts only the machine's derived provisioning key |
| After provisioning | Exactly the `access.*` you chose | Tailscale SSH policy; OpenSSH keys only, no root, no passwords; or nothing remote at all |
| Break-glass (opt-in) | A dormant Tailcat server | Starts only when every remote path has been down for 10 minutes. Client key allow list, plus the admins' SSH keys |

## Secrets

- **The fleet seed** (`secrets/fleet.yaml`) is encrypted to the admins only, **never to a
  machine**. Every machine's identity key, Tailcat key (and so its address) and provisioning
  SSH key are derived from the seed, the host name and a generation number. Whoever holds
  the seed can derive all of them, so guard your admin age key. Bring your own: a plain age
  key, or one held by a YubiKey, Ledger or other device through its age plugin
  (`secrets.agePlugins`), so the key never leaves the device.
- **A machine's `/etc/nixos` holds only its own.** An open or local machine gets its own
  folder and the fleet's part of its configuration: the fleet-wide settings, and the
  encrypted secrets file, the same one every machine's system already carries. Never the
  fleet repo, another machine's folder, or the fleet seed.
- **Nothing per machine is stored.** Only each machine's *public* identity is recorded, in
  its `identity.json`. Keys are derived into a RAM folder for one command and
  deleted when it ends. Nothing secret is written to disk on your laptop.
- **Nothing secret is ever in a Nix store path.** The USB image is built without keys, and
  `fleet image` adds the host's identity to the file afterwards. Store paths are readable by
  every user on a machine. Treat the finished image and the stick as secret, and delete
  the file after use.
- **Common secrets are common.** Every machine can decrypt all of `secrets/common.yaml`:
  every person's password hash, every Wi-Fi passphrase. Whoever takes over
  one machine has them. What only one machine needs belongs in `secrets/hosts/<name>.yaml`
  (`set-secret --host`), which no other machine can decrypt. Break-glass keys are kept there;
  `fleet sync` moves those of an older repo out of `common.yaml`. Git's history keeps the old
  copies, so if a machine may have been compromised, also raise `access.tailcat.generation`.
- **Tailscale keys are issued one at a time.** A machine gets a key for one device and one day, and
  deletes it once it has joined. What issues them, the OAuth client secret in `secrets/admin.yaml`,
  is for the admins only: no machine can decrypt it, and it can do nothing but add devices with
  your tags. The key on a USB stick lasts a week and is reusable, like the identity beside it: keep
  the stick as you would keep the machine.
- **Maintenance mode** has no passwords and no login prompt: only keys get in, `fleet`'s and those
  you gave it. It says who it is on its screen, and nothing secret. The image for any machine
  (`fleet image --any`) holds a reusable key to your tailnet but no machine's identity: whoever has
  it can add devices with your tags until the key ends, and decrypt nothing.
- **Each machine decrypts secrets with its own identity key.** sops's config is built by
  Nix from `secrets.admins` and each `identity.json`. If a machine is lost or
  compromised, bump `identity.generation` and reinstall it: its old key stops
  being a recipient.
- **The `fleet bootstrap` command contains the machine's Tailcat key.** Send it over a private
  channel.
- **The provisioning keys** (Tailcat key, SSH key) are deleted from the machine only after
  the real access paths are verified, and kept if verification fails, so you are never locked out.
- **Passwords** are typed with echo off, hashed, and stored encrypted (`set-secret`).
- **Wi-Fi passphrases** are common secrets: every machine can decrypt every network's
  passphrase. On disk they are root-only, but NetworkManager's settings dialog may reveal them
  to whoever sits at the desktop, so treat them as known to everyone who uses the machines,
  like any office Wi-Fi password. An image holds the passphrases of its machine's networks in plain
  text, next to the machine's own key: one more reason to keep the stick safe.

## Trust during the install

Host keys change at every stage (old system, maintenance mode, new system), so `fleet` does not pin
SSH host keys during provisioning. Trust comes from the route instead: Tailscale and Tailcat
are both WireGuard tunnels to a key you control (your tailnet's node, or the machine's
Tailcat key). With a plain `ssh:` route over an untrusted network, there is no such tunnel.
Prefer Tailscale or Tailcat there.

Once a machine is installed its key is known. Without Tailscale, `fleet deploy` of a sealed
machine and `fleet status` accept only the host key in its `identity.json`.

## Deploying from CI

CI needs no secret of the fleet: sealed machines deploy without an age key. What it does need is
a login as the deploy user, who has sudo. So whoever can run the deploy job, or change the
branch it deploys, controls every machine it reaches: protect both.

## Tailcat: why it is optional

Tailcat is a second way in that keeps working when the tailnet does not. The trade-offs:

- It is new, and makes **no stability promise** for its CLI, API or wire format. The flake pins
  its version, so your laptop and your machines always match.
- Without a direct path, it relays through **public DERP servers** (relays that pass encrypted traffic along), which are rate-limited and
  may be withdrawn. You can run your own `derper` instead.
- An address is a **bearer capability** for opening a tunnel. `fleet` always pairs it with an
  allow list of client keys and an SSH key, so the address alone gets nobody in. Addresses are
  derived, so they are the same every time: treat them as private anyway.

Turn it off with `access.tailcat.provisioning = false` (and leave `fallback` off) if a second
way in is not worth these trade-offs for you. Provisioning then depends on Tailscale alone.

## Why the template holds no real config

The template is shared: anyone may read or fork it. Your machines' names, keys and secrets
live only in your private fleet repo.
