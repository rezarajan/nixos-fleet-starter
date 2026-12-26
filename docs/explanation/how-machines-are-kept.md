# How machines are kept: sealed, open and local

*Explanation: where a machine's configuration lives, who may change it, and what each
`fleet` command moves where.*

## Two places a configuration can live

Every machine's configuration starts in the fleet repo, in its folder
(`hosts/managed/<name>/` or `hosts/local/<name>/`). The question is whether it *also* lives
on the machine, and who has the last word:

| | The repo | The machine's `/etc/nixos` | Who changes it |
| --- | --- | --- | --- |
| **sealed** | the whole truth | none | the fleet only |
| **open** | the source of truth | the machine's own files, and the fleet's part | the fleet (its part) and the owner (the rest) |
| **local** | where it started | everything, from the install on | the owner |

A machine's folder is shaped like `/etc/nixos` so that the two can be the same files: the
repo holds `configuration.nix`, `hardware-configuration.nix` and `facter.json`, and on an
open machine `/etc/nixos` holds the same, plus the fleet's part: `flake.nix`, `flake.lock`
and `fleet/` (the fleet-wide settings, the machine's settings, the encrypted secrets file and
`shared/`). The fleet's part is written by `fleet`, and replaced at each deploy; everything
else is the machine's own.

Both build with the same code (`lib/machine.nix`): the same modules, in the same order, from
the same files. So `sudo nixos-rebuild switch` on the machine and `nix build` in the repo give
the same system, store path for store path, when their files agree. The template's `export`
check holds every release to that.

A machine never learns about the repo. Its `/etc/nixos` names only the fleet template (at the
version the repo's `flake.lock` pins), and holds no other machine and not the fleet seed. An
admin who wants the repo on a machine clones it there, by choice.

## Installing an open machine

The install is the same for every kind ([how remote provisioning keeps its
connection](remote-provisioning.md)); an open or local machine gets one more thing on its new
disk: its `/etc/nixos`.

```mermaid
sequenceDiagram
    autonumber
    actor You as You (fleet repo)
    participant Inst as Maintenance mode (in RAM)
    participant Disk as The machine's disk

    You->>Inst: connect, record hardware (facter.json) and install facts (install.json)
    You->>You: build the system from the machine's folder
    You->>You: fleet export: its folder + the fleet's part = its /etc/nixos
    You->>Inst: hand over the plan: it partitions and installs the system by itself
    You->>Disk: write /etc/nixos (configuration.nix, hardware-configuration.nix,<br/>facter.json, flake.nix, flake.lock, fleet/)
    Inst->>Inst: reboot into the new system
    Note over Disk: sudo nixos-rebuild switch now builds<br/>the very system that was installed
```

## Deploying a sealed machine

The system is built where `fleet deploy` runs (your laptop, or CI), and copied whole. The
machine has nothing to keep: what the repo says is what runs.

```mermaid
sequenceDiagram
    autonumber
    actor You as You or CI (fleet repo)
    participant M as Sealed machine

    You->>You: fleet deploy: build each system from the repo
    You->>M: copy the system (only the store paths it lacks)
    You->>M: start a countdown to the previous system, then switch
    alt reached again on a new connection
        You->>M: stop the countdown
        Note over M: a change made on it by hand<br/>is gone after this
    else cut off by the new system
        M->>M: the countdown ends: back to the previous system
    end
```

## Deploying an open machine

The repo cannot build an open machine by itself: its owner may have changed
`configuration.nix` since. So the fleet sends its part, and the machine builds itself, with
its own files. Nothing changes on it until that build has succeeded.

```mermaid
sequenceDiagram
    autonumber
    actor You as You (fleet repo)
    participant M as Open machine
    participant Etc as its /etc/nixos

    You->>M: connect as the deploy user
    M-->>You: refused if /etc/nixos is a link (a clone of the repo: pull there instead)
    You->>M: send the export to /var/lib/fleet-deploy/next
    Etc->>M: its own files replace the repo's copies in next/<br/>(everything but flake.nix, flake.lock, fleet/)
    M->>M: nix build next/ (the fleet's part + its own configuration.nix)
    alt the build fails
        M-->>You: the error, with /etc/nixos and the running system unchanged
    else it builds
        M->>Etc: next/ becomes /etc/nixos
        M->>M: switch to the new system (undone as for a sealed one)
        M-->>You: deployed, and reachable
    end
```

The first deploy to a machine whose `/etc/nixos` was not written by the fleet keeps that one
as `/etc/nixos.before-fleet`, and takes the repo's copies of the machine's files instead.

## The owner's change, and bringing it home

The owner works as on any NixOS machine. The repo is the source of truth, so their work is
copied in when you want it there, after review: a reinstall then gives it back.

```mermaid
sequenceDiagram
    autonumber
    actor Owner as Owner (on the machine)
    participant Etc as /etc/nixos
    actor You as You (fleet repo)
    participant Repo as hosts/managed/<name>/

    Owner->>Etc: edit configuration.nix
    Owner->>Etc: sudo nixos-rebuild switch
    Note over Etc: later fleet deploys keep this file as it is
    You->>Etc: fleet fetch <name>: copy its own files (not the fleet's part)
    Etc->>Repo: configuration.nix, facter.json, its other files
    You->>Repo: git diff, then commit
```

A file the owner deletes stays in the repo until you delete it there too; fetch only copies.

## A hardware change

A new GPU, more RAM, another disk: the hardware report (`facter.json`) has to be recorded
again, on whichever side you are.

```mermaid
sequenceDiagram
    autonumber
    actor Owner as Owner (on the machine)
    participant M as The machine
    actor You as You (fleet repo)

    alt on an open or local machine
        Owner->>M: sudo fleet-hardware
        M->>M: nixos-facter writes /etc/nixos/facter.json<br/>(the previous one: /var/lib/fleet-hardware)
        Owner->>M: sudo nixos-rebuild switch
        You->>M: fleet fetch <name>, to keep the repo's copy
    else from the repo (any machine, sealed too)
        You->>M: fleet hardware <name>: nixos-facter runs on it
        M-->>You: the report: written to its folder in the repo<br/>(and to /etc/nixos on an open machine)
        You->>You: commit, then fleet deploy <name>
    end
```

## Making a USB stick on another machine

A stick carries a machine's identity, derived from the fleet seed, which only an admin's age
key decrypts. Any machine can make one, open ones included, while it acts for an admin: with
a clone of the repo and the admin's key, for as long as that takes.

```mermaid
sequenceDiagram
    autonumber
    actor You as Admin (laptop)
    participant W as A fleet machine
    participant Repo as The fleet repo

    You->>W: the repo (clone or copy) and your age key
    W->>W: fleet add <new> (a folder in hosts/managed)
    W->>W: fleet image <new>: sync first (the seed, <new>'s identity.json,<br/>secrets re-encrypted to it), then the image
    W->>Repo: commit, and push or pull back: the new machine's identity
    You->>W: copy the image off, then remove the key and the image from it
    Note over You: write the stick, boot the new machine from it,<br/>then fleet install <new> from the repo
```

The commit matters: without the new machine's `identity.json` and the re-encrypted secrets,
the installed machine could not decrypt its secrets.

## Why not one way for everything

- **Sealed only** would make every personal tweak a commit and a deploy: right for a lab,
  wrong for a developer's laptop.
- **Open only** would make the repo a suggestion: a server's configuration should not depend
  on what someone typed on it.
- **Local** exists because some machines leave: set up the fleet's way once, then handed
  over, with nothing from the fleet afterwards.

All three are the same folder, built by the same code. A machine can move between them by
changing `sealed`, or by moving its folder between `hosts/managed/` and `hosts/local/`.
