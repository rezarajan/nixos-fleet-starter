# How to run the fleet day to day

*How-to: deploy changes, update, undo, and look after users and secrets.*

## Deploy

```bash
fleet deploy front-desk              # one machine
fleet deploy                         # all installed machines (in-person-only and local ones are skipped)
fleet deploy --canary front-desk     # that one first; the rest only if it comes out well
```
Machines that are switched off catch up at the next deploy. An open machine keeps its own
`configuration.nix` through a deploy ([open machines](keep-open-machines.md)).

A machine that cannot be reached after a deploy goes back to its previous system by itself,
after ten minutes ([details](run-a-sealed-fleet.md#deploy)).

## See how the machines are

```bash
fleet status                         # or some: fleet status front-desk, @<tag>
```

| State | Meaning |
| --- | --- |
| `current` | It runs the very system the repo builds for it |
| `outdated` | It does not: deploy it |
| `open` | It answers. Its owner's changes are part of its system, so there is nothing to compare |
| `offline` | No answer |

It also shows units that failed, a kernel waiting for a reboot, and how full the disk is.
`--json` gives the same to your monitoring; `--fast` skips the comparison.

## Update everything

```bash
fleet update                         # the fleet template and its nixpkgs, checked, then deploy
```
or, the same by hand:
```bash
nix flake update && nix flake check && fleet deploy
```
It changes only `flake.lock`. Read the template's changes before deploying. If a setting was
renamed, the check warns with its new name: change it with `fleet set`
([why updates are safe](../reference/fleet-repo.md#updates-never-break-the-repo)).

## After a hardware change

```bash
fleet hardware front-desk            # or, on an open machine: sudo fleet-hardware
fleet deploy front-desk
```

## Undo a bad change

At boot, the menu lists the last 10 generations; pick an older one. Remotely:
```bash
ssh admin@front-desk sudo nixos-rebuild switch --rollback
```

## Users and passwords

Add or remove people with `fleet user-add` and `fleet user-remove` ([users](../reference/fleet-repo.md#users)), then deploy.
Set or change a password:
```bash
set-secret password alice
fleet deploy
```
Users cannot change their own passwords: the fleet repo is the only source.

## Restore a deleted file

Snapshots are taken hourly (12 kept), then daily (14), weekly (8) and monthly (6). Two sets
exist, on machines installed by `fleet install`:

| What | List them | Where |
| --- | --- | --- |
| `/home`: people's files | `snapper -c home list` | `/home/.snapshots` |
| `/`: system state (`/etc`, `/var/lib`, `/root`) | `snapper list` | `/.snapshots` |

The Nix store and `/var/log` are not in the `/` snapshots. Snapshots live on the same disk, so
they cover mistakes, not a failed disk.

## Rebuild a dead machine

Run `fleet install` again for the same host. Its keys are derived from the fleet seed and
its name, so the machine gets the same identity and the same Tailcat address, and the
recorded files in its folder are reused (an open machine gets back the `configuration.nix`
in the repo: `fleet fetch` it first if you can). The configuration comes back exactly. Files in
`/home` do not. To change a machine's key on purpose, bump `identity.generation` or
`access.tailcat.generation` ([access settings](../reference/access.md)) and reinstall.

## Turn on the Tailcat fallback

1. Turn on `access.tailcat.fallback` for the machine (`fleet set`, or in `site.json` for all) and run
   `fleet sync`. It stores the machine's derived Tailcat key as the secret
   `tailcat-key-<host>`. There is no key to make by hand. (`fleet install`, `adopt` and
   `image` do this themselves; `fleet deploy` does not, hence this step.)
2. Deploy: `fleet deploy front-desk`.
3. If every remote path is down for 10 minutes, the machine starts Tailcat on its own
   address. You can compute that address ahead of time, and connect:
   ```bash
   fleet address front-desk
   fleet connect front-desk
   ```
