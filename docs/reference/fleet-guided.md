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

Guided `fleet` only runs commands you could type yourself (`nix`, `fleet`, `colmena`,
`set-secret`, `fleet-config`) on the repo's files. Use it, the plain commands, or both.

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
| `update` | Updates the fleet template (`nix flake update fleet`), runs `nix flake check` (every installed machine evaluates, every setting is valid), then deploys if you said so. Only `flake.lock` changes ([why](fleet-repo.md#updates-never-break-the-repo)) |

Each journey is a few lines in [`scripts/journeys.txt`](../../scripts/journeys.txt): its
questions (typed, a list, or a searchable list), then its steps, each a title and one shell
line. Read it to see exactly what a journey runs, or add your own.

Each journey keeps its own answers, so one journey's answers never turn up in another's form.
A journey marked `! once` forgets its answers when done, so the next run asks again. The
others (`setup`, `install`, `deploy`, ...) keep them for next time, where you can change
them in the summary. A list line ending in `…` is typed: pick it, then type the value.

## Where things go

Everything the guide keeps is in the workspace `.fleet-guide/` of your fleet repo (its own
`.gitignore` keeps it out of git): `answers/<journey>`, progress, USB images, bootstrap
commands. Outside a fleet repo it is `$XDG_STATE_HOME/fleet-guide`. Deleting it only forgets
answers and progress.

## How a step runs

Each step is one shell line, run in the fleet repo:

- **With programs from the Nix store only.** The guide and its steps never use your `PATH`
  ([`lib/guide.nix`](../../lib/guide.nix)), so they run the same everywhere.
- **With a clean environment:** your answers, and what the tools need to find your own
  configuration: `HOME`, the `XDG_*` folders, `SSH_AUTH_SOCK`, `SOPS_*` (`SOPS_AGE_KEY_FILE`
  defaults to `setup`'s `key` answer) and `NIX_CONFIG` (flakes are turned on for the step).
  Your Nix, git, jj and SSH settings apply, as they do when you type the commands.

Writing a USB stick needs root: that one step runs through the system's `sudo`, with the
same Nix-store programs.
