# Guided `fleet`

*Reference: `fleet` with no command, or a journey, walks you through a task.*

```bash
fleet                                # pick a journey
fleet install host=front-desk        # a journey, with answers given up front
fleet install front-desk --via ...   # a full command: runs directly, as in the fleet reference
```

Outside the dev shell, `nix run` in the fleet repo (`nix run . -- install host=front-desk`).
`nix run github:rezarajan/nixos-fleet-starter` works anywhere: in a fleet repo it runs that
repo's own `fleet`, starting version control first if the repo has none; anywhere else it runs
`new`.

When it starts in a fleet repo, `fleet` says on one line if the template upstream has moved
on from the commit `flake.lock` pins (`git ls-remote`; silent when offline).

## How a journey runs

1. It asks for the answers it needs that it doesn't have yet, on one form: enter goes on,
   shift+tab goes back to change an earlier answer, and a list made from an earlier answer
   is made again when that answer changes. ctrl+c leaves without running anything.
2. It shows a summary: the answers and every step. **Run**, **Change the answers** (the form
   again, filled in), **Start over**, or **Quit**. Nothing runs before Run.
3. It runs the steps in order. A step that needs you to do something (booting a stick) waits
   for you to say it is done. If a step fails, fix the cause and run the journey again: it
   resumes at that step.

A confirmation (`remove`'s "Remove it?", `update`'s "Deploy?") is a question like the others:
it is on the form and in the summary, and its step refuses unless the answer is yes. So
`fleet remove host=pc sure_host=yes --yes` runs without a terminal.

| Option | Meaning |
| --- | --- |
| `name=value` | An answer. A changed answer starts the journey over |
| `--yes` | Skip the summary. Every answer must be given |
| `--fresh` | Start the journey over |

## Journeys

| Journey | Does |
| --- | --- |
| `new` | Creates a fleet repo from the template, and starts git or jj in it. Not needed if you made one with `nix flake new` |
| `init` | Starts git or jj in this fleet repo (Nix needs it). `nix run github:…` does it for you |
| `setup` | First time, all guided: makes or picks your age and SSH keys, asks the time zone, Tailcat region, people and Wi-Fi, writes `site.json`, and stores the Tailscale key, passwords and Wi-Fi passphrase |
| `add`, `remove` | Adds a machine to `hosts.json`, or removes it (and what `fleet` recorded about it) |
| `set` | Changes any setting: fleet-wide, of one machine, person or Wi-Fi network. Pick the target, the setting, then a valid value from a list (`true`/`false`, the boot loaders, time zones, ...), or `add…`/`remove` for lists, or `unset` for the default |
| `user-add`, `user-remove`, `wifi-add`, `wifi-remove` | People and Wi-Fi networks, with their passwords and passphrases |
| `secret` | Stores any secret the fleet needs (lists which are missing) |
| `install`, `usb`, `reach`, `adopt` | Puts it on the hardware. `usb` writes the stick for you (through `sudo`) |
| `deploy`, `connect` | Day to day |
| `update` | Updates the fleet template (`nix flake update fleet`), checks that every installed machine evaluates with it, then deploys if you said so. Nothing in the repo changes ([why](fleet-repo.md#updates-never-break-the-repo)) |

Each journey is a few lines in [`scripts/journeys.txt`](../../scripts/journeys.txt): its
questions (typed, a list, or a searchable list), then its steps, each a title and one shell
line. Read it to see exactly what a journey runs, or add your own.

A journey marked `! once` forgets its answers when done, so the next run asks again. A list
line ending in `…` is typed: pick it, then type the value.

## Where things go

Everything the guide keeps is in the workspace `.fleet-guide/` of your fleet repo (its own
`.gitignore` keeps it out of git): `answers`, progress, USB images, bootstrap commands. Outside
a fleet repo it is `$XDG_STATE_HOME/fleet-guide`.

## The sandbox

Every step runs in [bubblewrap](https://github.com/containers/bubblewrap):

- **Programs from the Nix store only.** The guide and its steps never use your `PATH`
  ([`lib/guide.nix`](../../lib/guide.nix)).
- **A clean environment.** Steps get only your answers, `HOME`, `SOPS_AGE_KEY_FILE` (or the
  `key` answer) and `SSH_AUTH_SOCK`.
- **Read-only, except the fleet repo and the workspace.** Tools keep their config, caches and
  state in the workspace (`XDG_*_HOME`), never in your home folder. Your keys are read where
  they are.

- **Your keys' folders are writable too**, so `setup` can make new keys there.

Writing a USB stick needs root: that one step runs through the system's `sudo` (with
Nix-store programs), outside the sandbox.
