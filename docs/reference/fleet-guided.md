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

## The app

`fleet` with no journey opens the app: the journeys by section, with a dashboard of the fleet
beside them (machines and whether each is installed, how it is reached, whether its disk is
encrypted; people, Wi-Fi networks, which secrets are stored). Type to search the journeys.
**Next** suggests what to do now (set up, add a machine, store a missing secret, install a
machine that is not installed yet): ctrl+n starts it. tab moves to the machines, where `i`
installs, `c` connects, `d` deploys, `s` changes a setting and `x` removes the one chosen.

## How a journey runs

1. **The form.** It asks for the answers it does not have yet, on one form: enter goes on,
   shift+tab goes back to any earlier answer, and a list made from an earlier answer is made
   again when that answer changes. Lists are searched by typing. esc goes back; nothing has run. Only ctrl+c quits the program.
2. **Secrets on the form.** Passwords, the Tailscale OAuth client, Wi-Fi passphrases and an encrypted
   machine's disk passphrase are asked on the same form, hidden, a password twice. A typo is
   caught at once, and shift+tab goes back to fix it. They are never saved: for the run they
   are files in a private directory on tmpfs (`$FLEET_SECRETS`, mode 600), deleted when the
   app ends. set-secret and `fleet install` read them from there.
3. **The review.** The answers, the secrets as dots, and every step with its command. enter
   runs; `e` changes the answers (the form again, filled in), `r` starts over, esc goes back.
   A journey that erases a disk (`install`, `usb`, `reach`) or replaces a system (`adopt`)
   runs only once you type the machine's name.
4. **The run.** Each step in turn, with a spinner and how long it took. A `fleet` command
   shows its phases as they happen (connecting, switching to maintenance mode, building,
   installing, handing over, verifying), each with its time and checks, and its output in a
   box below (`l`: full screen; ↑↓ scrolls). A step that needs your terminal (writing a USB
   stick with sudo, a shell on a machine) gets it, then the app comes back. A step you do
   yourself (booting a stick) waits for enter. ctrl+c twice stops a step.
5. **When a step fails**, its output and fleet's own reason stay on screen. Fix the cause,
   then `r` runs it again: the steps before it do not run twice, now or next time.

A confirmation (`remove`'s "Remove it?", `update`'s "Deploy?") is a question like the others:
it is on the form and in the review, and its step refuses unless the answer is yes. So
`fleet remove host=pc sure_host=yes --yes` runs without a terminal.

## Without the app

With `--yes`, or without a terminal (a script, CI), a journey prints plain output instead:
every answer must be given as `name=value`, steps run one after the other with their output as
is, and secrets are typed (or piped) where the step asks for them, as `set-secret` and
`fleet install` do. A journey that erases a disk asks you to type the machine's name unless
`--yes` is given.

| Option | Meaning |
| --- | --- |
| `name=value` | An answer. A changed answer starts the journey over |
| `--yes` | Plain output, no app (above). Every answer must be given |
| `--fresh` | Start the journey over |

## Journeys

| Journey | Does |
| --- | --- |
| `new` | Creates a fleet repo from the template, and starts git or jj in it. Not needed if you made one with `nix flake new` |
| `init` | Starts git or jj in this fleet repo (Nix needs it). `nix run github:…` does it for you |
| `setup` | First time, all guided: makes or picks your age and SSH keys, asks the time zone, Tailcat region, people and Wi-Fi, writes `site.json`, and stores the Tailscale key, passwords and Wi-Fi passphrase |
| `add`, `remove` | Adds a machine (its folder in `hosts/managed/` or `hosts/local/`, sealed, open or local), or removes it and what `fleet` recorded about it |
| `deploy` | `fleet deploy`, for the machines you name, or all |
| `hardware`, `fetch` | `fleet hardware` and `fleet fetch` for one machine |
| `migrate` | `fleet migrate`, after you confirm, then `nix flake check` |
| `set` | Changes any setting: fleet-wide, of a tag, one machine, person or Wi-Fi network. Pick the target, the setting, then a valid value from a list (`true`/`false`, the boot loaders, time zones, ...), or `add…`/`remove` for lists, or `unset` for the default |
| `user-add`, `user-remove`, `wifi-add`, `wifi-remove` | People and Wi-Fi networks, with their passwords and passphrases |
| `secret` | Stores any secret the fleet or one machine needs (lists which are missing; `<machine>:<name>` is that machine's own) |
| `status` | `fleet status`, for the machines or tags you name, or all |
| `install`, `usb`, `reach`, `adopt` | Puts it on the hardware. `usb` writes the stick for you (through `sudo`) |
| `image` | Writes a machine's USB installer image to a file you choose, to write to a stick yourself (or on another computer). Refuses a place inside the fleet repo: the image holds the machine's keys |
| `image-any`, `machines`, `factory` | One image for many machines; the machines that wait after starting from it; what images can be made of |
| `deploy`, `connect` | Day to day |
| `update` | Updates the fleet template (`nix flake update fleet`), runs `nix flake check` (every installed machine evaluates, every setting is valid), then deploys if you said so. Only `flake.lock` changes ([why](fleet-repo.md#updates-never-break-the-repo)) |

Each journey is a few lines in [`scripts/journeys.txt`](../../scripts/journeys.txt): its
questions (typed, a list, a searchable list, or a secret), then its steps, each a title and
one shell line (or `note:`, `you:`, `tty:`, `sudo`). Its header explains the syntax. Read it
to see exactly what a journey runs. Your own go in a `journeys.txt` in your fleet repo, in the same
syntax: they show up after these.

Each journey keeps its own answers, so one journey's answers never turn up in another's form.
A journey marked `! once` forgets its answers when done, so the next run asks again. The
others (`setup`, `install`, `deploy`, ...) keep them for next time, where you can change
them in the review. A list line ending in `…` is typed: pick it, then type the value.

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
  configuration: `HOME`, the `XDG_*` folders, `SSH_AUTH_SOCK`, `GNUPGHOME`, `GPG_TTY`, `SOPS_*` (`SOPS_AGE_KEY_FILE`
  defaults to `setup`'s `key` answer) and `NIX_CONFIG` (flakes are turned on for the step).
  Your Nix, git, jj and SSH settings apply, as they do when you type the commands. So does
  commit signing with GPG: the step's own `gpg` talks to your running `gpg-agent`.

Writing a USB stick needs root: that one step runs through the system's `sudo`, with the
same Nix-store programs.
