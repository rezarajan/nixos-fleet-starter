# How to run a sealed fleet

*How-to: machines that only the fleet changes, so the repo is the whole truth: servers, lab
and classroom PCs, kiosks. Deployed by you or by CI.*

How it works, with each step drawn out: [how machines are kept](../explanation/how-machines-are-kept.md).

A sealed machine has no `/etc/nixos`. What runs on it is what the repo says, nothing else:
a change made on the machine by hand lasts only until the next deploy.

## The files

```
hosts/managed/lab-01/
  host.json                    { "sealed": true, … }
  configuration.nix            its own NixOS settings (optional: imports hardware-configuration.nix)
  hardware-configuration.nix
  facter.json, install.json, identity.json   recorded by fleet install
shared/default.nix             settings for every machine (optional)
```

## Add one

```bash
fleet add                      # name: lab-01, kind: sealed
fleet install lab-01           # or fleet image lab-01 for a blank PC
git add -A && git commit -m "lab-01"
```
or by hand: make the folder with `host.json` `{ "sealed": true }`, and copy
`configuration.nix` and `hardware-configuration.nix` from another machine.

To seal a machine that is open: `fleet set` › the machine › `sealed` › `true`, deploy it,
then delete its `/etc/nixos` (`sudo rm -r /etc/nixos`): nothing reads it any more.

## Deploy

```bash
fleet deploy                         # every installed machine, sealed and open
fleet deploy lab-01,lab-02           # some of them
fleet deploy @lab                    # those with a tag (@sealed and @open work too)
fleet deploy --canary lab-01         # lab-01 first; the others only if it comes out well
fleet deploy --dry-run               # build everything, change nothing
fleet status                         # what each one runs, and whether it answers
```

Everything is built first, here or in CI, so a mistake that does not build reaches no machine.
Then ten machines at a time (`--parallel`) get their system. One that fails or is switched off
does not stop the others, and the summary names it.

**A bad deploy undoes itself.** After the switch, the machine waits to be reached again on a new
connection. If that does not happen within ten minutes (`--rollback <seconds>`), because the new
system broke its network or its firewall, say, it goes back to the one it ran before. It does so
at once if the switch itself fails.

The sealed machines are a [Colmena](https://github.com/zhaofengli/colmena) hive too, with their
tags: `colmena exec --on @lab -- uptime`. `colmena apply` works, without the canary and the undo.

## From CI

Nothing here needs CI: every command runs from your computer. If you use one, a job needs the repo, Nix, a route to the machines (a tailnet login for the runner,
tagged so your access policy lets it in as `admin`) and no secrets: everything secret is
already encrypted in `secrets/`, and each machine decrypts its own.

```bash
nix flake check                      # every machine, evaluated: a wrong setting fails here
nix run . -- deploy @sealed --canary lab-01
```

An open machine takes an admin's age key to deploy, so CI deploys `@sealed`.

Keep `fleet install` and `fleet image` with a person: they need the fleet seed, which only
admins can decrypt.

## After a hardware change

```bash
fleet hardware lab-01          # runs nixos-facter on it, writes hosts/managed/lab-01/facter.json
git diff && git commit -am "lab-01: new GPU"
fleet deploy lab-01
```

## Update

```bash
fleet update                   # nix flake update, nix flake check, then deploy
```
