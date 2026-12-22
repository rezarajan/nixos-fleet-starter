# How to run the fleet day to day

*How-to: deploy changes, update, undo, and look after users and secrets.*

## Deploy

```bash
colmena apply --on front-desk        # one machine
colmena apply                        # all installed machines (in-person-only ones are skipped)
colmena exec --on @workstations -- uptime
```
Machines that are switched off catch up at the next deploy.

## Update everything

```bash
fleet update                         # the fleet template and its nixpkgs, checked, then deploy
```
or, the same by hand:
```bash
nix flake update && nix flake check && colmena apply
```
It changes only `flake.lock`. Read the template's changes before deploying. If a setting was
renamed, the check warns with its new name: change it with `fleet set`
([why updates are safe](../reference/fleet-repo.md#updates-never-break-the-repo)).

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
colmena apply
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
recorded `hosts/<name>/` files are reused. The configuration comes back exactly. Files in
`/home` do not. To change a machine's key on purpose, bump `identity.generation` or
`access.tailcat.generation` ([access settings](../reference/access.md)) and reinstall.

## Turn on the Tailcat fallback

1. Turn on `access.tailcat.fallback` for the machine (`fleet set`, or in `site.json` for all) and run
   `fleet sync`. It stores the machine's derived Tailcat key as the secret
   `tailcat-key-<host>`. There is no key to make by hand. (`fleet install`, `adopt` and
   `image` do this themselves; `colmena apply` does not, hence this step.)
2. Deploy: `colmena apply --on front-desk`.
3. If every remote path is down for 10 minutes, the machine starts Tailcat on its own
   address. You can compute that address ahead of time, and connect:
   ```bash
   fleet address front-desk
   fleet connect front-desk
   ```
