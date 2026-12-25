# One machine's `fleet` programs, built from its evaluated configuration. Everything that
# depends on the config is decided here, by Nix: which access paths to set up and verify,
# the system and disk script to install, the deploy user, the Tailcat region and key
# generations. Each program is a short, straight list of the steps in this directory.
#
#   install   connect, switch to the fleet installer, record its hardware, then `finish`
#   finish    (second half of install: needs the recorded hardware, so it is built after);
#             a machine that is not sealed gets its /etc/nixos (`export`)
#   deploy    sealed: send the system built here, switch. Otherwise: send the fleet's part of
#             /etc/nixos, build on the machine with its own files, switch. Either way the machine
#             goes back by itself if it cannot be reached after the switch (activate.nix).
#             `fleet deploy` runs these (deploy.nix); exit 75: no answer, 4: some units failed
#   export    its /etc/nixos, written to a folder
#   hardware  record its hardware again (and, if not sealed, in its /etc/nixos)
#   fetch     copy its own files from /etc/nixos into its folder in the fleet repo
#   adopt     connect, install identity, activate with test, verify, switch, clean up
#   image     USB stick image carrying this machine's identity
#   connect   a shell, over whichever route answers
#   rejoin    a new Tailscale key, for a machine that was removed from the tailnet
#   address   its Tailcat address
#   bootstrap a command to paste on it, serving its own Tailcat address
{
  lib,
  writeShellApplication,
  coreutils,
  nix,
  nixos-anywhere,
  git,
  jq,
  gnutar,
  steps,
  system,
  name,
  kind,
  rel,
  sealed,
  export,
  config,
  freshLoader,
  hasInstallFacts,
  hostKey,
}:
let
  inherit (config.fleet) access;
  inherit (access) address;
  tc = access.tailcat;
  usesTailcat = tc.provisioning || tc.fallback;
  deploy = config.fleet.deployUser;
  bool = b: if b then "1" else "0";
  # It has an /etc/nixos of its own: not sealed, and in the current layout (export).
  withEtc = !sealed && kind != "legacy";
  migrateFirst = "${name} is not sealed, but is described in hosts.json (the first layout): move it to hosts/managed first: fleet migrate";
  # `uname -m` of the architecture this machine is built for, checked on the real machine.
  cpu = lib.head (lib.splitString "-" config.nixpkgs.hostPlatform.system);

  # The options a program takes: its variable, its default, and whether it takes a value.
  optionSpecs = {
    via = {
      default = "";
      value = true;
    };
    wait = {
      default = "1800";
      value = true;
    };
    yes = {
      default = "no";
      value = false;
    };
    out = {
      default = "";
      value = true;
    };
    user = {
      default = "";
      value = true;
    };
    rollback = {
      default = "600";
      value = true;
    };
  };
  # A deploy does not wait for a machine as an install does: it may simply be off.
  deployDefaults.wait = "60";
  # Parses exactly the options a program declares; anything else is an error.
  parseOptions =
    defaults: opts:
    let
      default = o: defaults.${o} or optionSpecs.${o}.default;
      arm =
        o:
        if optionSpecs.${o}.value then
          ''--${o}) [ $# -ge 2 ] || { echo "fleet: --${o} needs a value" >&2; exit 2; }; ${o}=$2; shift ;;''
        else
          "--${o}) ${o}=yes ;;";
    in
    if opts == [ ] then
      ''
        via=""
        [ $# -eq 0 ] || { echo "fleet: unexpected argument $1" >&2; exit 2; }
      ''
    else
      ''
        via=""
        ${lib.concatMapStrings (o: "${o}=${lib.escapeShellArg (default o)}\n") (lib.remove "via" opts)}
        while [ $# -gt 0 ]; do
          case "$1" in
            ${lib.concatMapStringsSep "\n      " arm opts}
            *) echo "fleet: unknown option $1" >&2; exit 2 ;;
          esac
          shift
        done
      '';

  # Shared opening of every program: its options, a RAM folder for this run's keys, and the
  # session (keys derived, routes: --via, then its name, its access.address, its Tailcat address).
  session = opts: ''
    flake=''${FLEET_FLAKE:-$PWD}
    ${parseOptions (if lib.elem "rollback" opts then deployDefaults else { }) opts}
    rt=$(mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/fleet.XXXXXX")
    trap 'rm -rf "$rt"' EXIT
    step() { echo "==> $*" >&2; }
    fleet-session "$rt" "$flake" ${name} ${toString config.fleet.identity.generation} \
      ${toString tc.generation} ${if usesTailcat then toString tc.region else "0"} \
      ${lib.escapeShellArg (lib.concatStringsSep "," tc.allowedClients)} \
      ''${via:+"$via"} tailscale:${name} ${lib.optionalString (address != null) "ssh:${address}"}
  '';

  program =
    cmd: opts: text:
    writeShellApplication {
      name = "fleet-${cmd}-${name}";
      runtimeInputs = steps ++ [
        coreutils
        nix
        nixos-anywhere
        git
        jq
        gnutar
      ];
      text = session opts + text;
    };

  # A command that does not apply to this machine, as Nix already knows: just say why.
  refuse =
    cmd: why:
    writeShellApplication {
      name = "fleet-${cmd}-${name}";
      text = ''
        echo ${lib.escapeShellArg "fleet: ${why}"} >&2
        exit 1
      '';
    };

  # For the programs that change a machine: stop with the way back in, or ask first.
  guards = ''
    # The machine must be what this configuration is built for, before anything is changed.
    arch() {
      got=$(fleet-on "$rt" root uname -m)
      [ "$got" = ${cpu} ] || { echo "fleet: ${name} is built for ${cpu}, but the machine is $got. Say which: fleet set (machine ${name}, system)" >&2; exit 1; }
    }
    keep() {
      echo "fleet: stopped. The provisioning access stays, so you can get in: fleet connect ${name}" >&2
      echo "  then: sudo systemctl stop fleet-tailcat-provision; sudo rm -rf /var/lib/fleet-provision" >&2
      exit 1
    }
    confirm() {
      [ "$yes" = yes ] && return 0
      { : </dev/tty; } 2>/dev/null || { echo "fleet: $1 Run this at a terminal, or pass --yes." >&2; exit 1; }
      echo "$1 Type ${name} to continue:" >&2
      read -r answer </dev/tty; [ "$answer" = ${name} ] || { echo "aborted" >&2; exit 1; }
    }
  '';

  # The Tailscale key it joins with (authkey.nix): for one device and a day, or a week for a USB
  # stick, which may be booted more than once.
  authKey =
    lifetime: reusable:
    lib.optionalString access.tailscale.enable ''
      fleet-authkey "$rt" "$flake" ${name} ${toString lifetime} ${lib.boolToString reusable} \
        ${lib.escapeShellArg (lib.concatStringsSep "," access.tailscale.tags)} ${lib.escapeShellArg (toString access.tailscale.clientId)}
    '';
  day = 86400;

  # The disk passphrase, before anything changes: from the guided fleet (its form puts it in
  # $FLEET_SECRETS), else typed here, twice. Kept only in $rt (deleted on exit), and handed to
  # disko at install time; it is never stored.
  passphrase = ''
    umask 077
    if [ -s "''${FLEET_SECRETS:-/nonexistent}/disk-passphrase" ]; then
      cp "$FLEET_SECRETS/disk-passphrase" "$rt/disk-passphrase"
    else
      { : </dev/tty; } 2>/dev/null || { echo "fleet: ${name}'s disk is encrypted: run this at a terminal to type its passphrase" >&2; exit 1; }
      while :; do
        IFS= read -rsp "Disk passphrase for ${name} (typed at boot until a TPM is enrolled): " p </dev/tty; echo >&2
        IFS= read -rsp "Type it again: " p2 </dev/tty; echo >&2
        if [ -z "$p" ]; then echo "    it cannot be empty" >&2
        elif [ "$p" != "$p2" ]; then echo "    the two entries differ: again" >&2
        else break; fi
      done
      printf '%s' "$p" >"$rt/disk-passphrase"
      unset p p2
    fi
  '';

  # Verify each end-state access path on its own; only then may the provisioning access go.
  verify = ''
    step "Verifying ${name}'s access paths"
    fleet-verify "$rt" ${name} ${deploy} ${bool access.tailscale.enable} \
      ${
        bool (access.ssh.enable && access.ssh.lan)
      } ${bool (!access.remote)} ${bool config.fleet.desktop.enable} ${
        lib.optionalString (address != null) address
      } || keep
  '';
  clean = ''
    step "Removing provisioning access"
    fleet-cleanup "$rt" ${deploy}
  '';
  verifyThenClean = verify + clean;

  toplevel = config.system.build.toplevel;
  # deploy: a machine that is off is no failure of the rollout (exit 75).
  answers = ''
    fleet-wait "$rt" ${deploy} up "$wait" || { echo "fleet: ${name} does not answer (fleet connect ${name}, or --via <route>)" >&2; exit 75; }
  '';
in
{
  install =
    if !config.fleet.disk.manage then
      refuse "install" "${name} keeps its disks (disk.manage = false): use fleet adopt"
    else
      program "install" [ "via" "wait" "yes" ] ''
        ${guards}
        step "Connecting to ${name}"
        fleet-wait "$rt" root up "$wait" || { echo "fleet: nothing answered (fleet image, or --via <route>)" >&2; exit 1; }
        arch
        confirm "This ERASES the disk of the machine reached above and installs ${name}."
        ${lib.optionalString config.fleet.disk.encrypt passphrase}
        ${authKey day false}
        step "Switching ${name} to the fleet installer"
        fleet-switch "$rt" ${name}
        step "Recording ${name}'s hardware"
        fleet-record "$rt" "$flake" ${rel} ${lib.trivial.release} ${freshLoader}
        step "Building ${name}"
        nix run "$flake#legacyPackages.${system}.fleet.hosts.${name}.finish" -- "$rt"
      '';

  # Built only after `install` recorded the hardware: it contains the system itself.
  finish = writeShellApplication {
    name = "fleet-finish-${name}";
    runtimeInputs = steps ++ [
      coreutils
      nixos-anywhere
    ];
    text = ''
      rt=$1
      step() { echo "==> $*" >&2; }
      keep() { echo "fleet: stopped. The provisioning access stays: fleet connect ${name}" >&2; exit 1; }
      ${lib.optionalString withEtc ''
        # Its own /etc/nixos: the fleet's part, and its configuration.nix to change there.
        mkdir -p "$rt/extra/etc" && cp -r --no-preserve=mode ${export} "$rt/extra/etc/nixos"
      ''}
      step "Installing ${name} on ${
        lib.concatMapStringsSep ", " (d: d.device) (lib.attrValues config.disko.devices.disk)
      } (${config.fleet.boot.loader})"
      # The disk passphrase, for an encrypted disk (an array: none at all otherwise).
      keys=(${lib.optionalString config.fleet.disk.encrypt ''--disk-encryption-keys /tmp/luks-passphrase "$rt/disk-passphrase"''})
      PATH="$rt/conn/bin:$PATH" nixos-anywhere --phases disko,install \
        --store-paths ${config.system.build.diskoScript} ${config.system.build.toplevel} \
        "''${keys[@]}" --extra-files "$rt/extra" -i "$rt/id/provision_key" --target-host root@fleet-target
      step "Handing over and rebooting"
      fleet-handover "$rt" ${bool access.tailscale.enable} ${bool tc.provisioning}
      fleet-wait "$rt" ${deploy} gone 120 || true
      fleet-wait "$rt" ${deploy} up 900 || keep
      if fleet-on "$rt" ${deploy} 'test -e /etc/fleet-installer' 2>/dev/null; then
        echo "fleet: it booted the installer again: remove the USB stick or put the disk first" >&2; keep
      fi
      ${verifyThenClean}
      step "${name} is installed and reachable as configured"
      ${lib.optionalString withEtc ''echo "    its configuration is in /etc/nixos on it: change configuration.nix there, then sudo nixos-rebuild switch" >&2''}
    '';
  };

  adopt =
    if config.fleet.disk.manage then
      refuse "adopt" "${name} is partitioned by the fleet (disk.manage = true): use fleet install"
    else
      program "adopt" [ "via" "wait" "yes" ] ''
        ${guards}
        step "Connecting to ${name}"
        fleet-wait "$rt" root up "$wait" || { echo "fleet: nothing answered; pass --via <its current route>" >&2; exit 1; }
        arch
        confirm "This REPLACES the users, services and configuration of the machine reached above (disks are kept)."
        ${authKey day false}
        step "Installing ${name}'s identity"
        if [ -s "$rt/id/tailscale-auth-key" ]; then
          fleet-on "$rt" root "install -D -m 400 /dev/stdin /var/lib/fleet-tailscale/auth-key" < "$rt/id/tailscale-auth-key"
        fi
        fleet-on "$rt" root 'test ! -f /etc/ssh/ssh_host_ed25519_key || cp -n /etc/ssh/ssh_host_ed25519_key /etc/ssh/ssh_host_ed25519_key.pre-fleet'
        fleet-on "$rt" root "install -D -m 400 /dev/stdin /etc/ssh/ssh_host_ed25519_key" < "$rt/id/ssh_host_ed25519_key"
        fleet-on "$rt" root "install -D -m 444 /dev/stdin /etc/ssh/ssh_host_ed25519_key.pub" < "$rt/id/ssh_host_ed25519_key.pub"
        ${lib.optionalString tc.provisioning ''fleet-provision "$rt" /var/lib/fleet-provision/tailcat''}
        step "Copying the system"
        # Locally built paths are not signed: the machine trusts root, so skip signature checks
        # (as nixos-anywhere and Colmena do).
        PATH="$rt/conn/bin:$PATH" nix copy --no-check-sigs --to ssh-ng://root@fleet-target ${config.system.build.toplevel}
        step "Activating with test (a reboot undoes it)"
        fleet-activate "$rt" root ${config.system.build.toplevel} test ${deploy} || keep
        fleet-wait "$rt" ${deploy} up 300 || keep
        ${verify}
        step "Making it permanent"
        fleet-activate "$rt" ${deploy} ${config.system.build.toplevel} switch || keep
        ${lib.optionalString withEtc ''
          # Its /etc/nixos becomes the fleet's, so that nixos-rebuild there builds this system;
          # the one it had is kept beside it.
          step "Writing ${name}'s /etc/nixos"
          tar -C ${export} -c . | fleet-on "$rt" ${deploy} 'set -e
            if [ -e /etc/nixos ]; then rm -rf /etc/nixos.before-fleet; mv /etc/nixos /etc/nixos.before-fleet; fi
            mkdir -p /etc/nixos && tar -C /etc/nixos -x --no-same-owner && chmod -R u+w /etc/nixos'
          echo "    ✓ its own configuration: /etc/nixos (the one it had: /etc/nixos.before-fleet)" >&2
        ''}
        ${clean}
        step "${name} adopted and reachable as configured"
      '';

  # Sealed: built here, and the system sent. Otherwise the machine builds itself:
  # it gets the fleet's part of /etc/nixos (flake.nix, flake.lock, fleet/), keeps its own
  # files, builds with both, and only then is its /etc/nixos replaced and the system switched.
  deploy =
    if kind == "local" then
      refuse "deploy" "${name} is a local machine: once installed it is on its own (move it to hosts/managed for the fleet to deploy it)"
    else if !config.fleet.access.remote then
      refuse "deploy" "${name} has no remote access path: it is operated in person"
    else if sealed then
      writeShellApplication {
        name = "fleet-deploy-${name}";
        runtimeInputs = steps ++ [
          coreutils
          nix
        ];
        text = ''
          ${parseOptions deployDefaults [
            "via"
            "rollback"
            "wait"
          ]}
          rt=$(mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/fleet.XXXXXX")
          trap 'rm -rf "$rt"' EXIT
          step() { echo "==> $*" >&2; }
          fleet-direct "$rt" ${name} ${lib.escapeShellArg hostKey} "''${via:-${
            lib.optionalString (address != null) "ssh:${address}"
          }}"
          step "Connecting to ${name}"
          ${answers}
          if [ "$(fleet-on "$rt" ${deploy} 'readlink -f /run/current-system /nix/var/nix/profiles/system' | sort -u)" = ${toplevel} ]; then
            step "${name} already runs this system"
            exit 0
          fi
          step "Copying the system to ${name}"
          PATH="$rt/conn/bin:$PATH" nix copy --no-check-sigs --substitute-on-destination --to ssh-ng://${deploy}@fleet-target ${toplevel}
          step "Switching ${name}"
          fleet-activate "$rt" ${deploy} ${toplevel} switch ${deploy} "$rollback" || { echo "fleet: ${name} did not switch; see above" >&2; exit 1; }
          [ ! -e "$rt/degraded" ] || exit 4
          step "${name} is deployed"
        '';
      }
    else if !withEtc then
      refuse "deploy" migrateFirst
    else
      program "deploy" [ "via" "rollback" "wait" ] ''
        on() { fleet-on "$rt" ${deploy} "$@"; }
        step "Connecting to ${name}"
        ${answers}
        if on 'test -L /etc/nixos'; then
          echo "fleet: /etc/nixos on ${name} is a link (to a checkout of the fleet repo): pull there, then sudo nixos-rebuild switch" >&2
          exit 1
        fi
        step "Sending the fleet's part of its /etc/nixos"
        tar -C ${export} -c . | on 'rm -rf /var/lib/fleet-deploy && mkdir -p /var/lib/fleet-deploy/next && tar -C /var/lib/fleet-deploy/next -x --no-same-owner'
        # Its own files stay its own: they replace the copies just sent (from the fleet repo).
        on 'sh -s' <<'EOF'
        set -e
        n=/var/lib/fleet-deploy/next
        chmod -R u+w "$n"
        if [ -f /etc/nixos/fleet/machine.json ]; then
          tar -C /etc/nixos -c --exclude=./fleet --exclude=./flake.nix --exclude=./flake.lock --exclude=./result . | tar -C "$n" -x
        elif [ -e /etc/nixos ]; then
          echo "    ! its /etc/nixos was not the fleet's: it is kept as /etc/nixos.before-fleet" >&2
        fi
        EOF
        step "Building ${name} on it, with its own configuration.nix"
        on 'sh -s' <<'EOF' || { echo "fleet: ${name} did not build: nothing changed on it. The error is above (its configuration.nix, or the fleet's part)" >&2; exit 1; }
        set -e
        nix --extra-experimental-features 'nix-command flakes' build --no-write-lock-file \
          --out-link /var/lib/fleet-deploy/result \
          "path:/var/lib/fleet-deploy/next#nixosConfigurations.${name}.config.system.build.toplevel"
        EOF
        step "Switching ${name}"
        on 'sh -s' <<'EOF'
        set -e
        if [ -e /etc/nixos ] && [ ! -f /etc/nixos/fleet/machine.json ]; then rm -rf /etc/nixos.before-fleet; mv /etc/nixos /etc/nixos.before-fleet; fi
        rm -rf /etc/nixos.fleet-old
        if [ -e /etc/nixos ]; then mv /etc/nixos /etc/nixos.fleet-old; fi
        mv /var/lib/fleet-deploy/next /etc/nixos
        rm -rf /etc/nixos.fleet-old
        EOF
        fleet-activate "$rt" ${deploy} "$(on 'readlink -f /var/lib/fleet-deploy/result')" switch ${deploy} "$rollback" || { echo "fleet: ${name} did not switch: its new /etc/nixos is in place; see above" >&2; exit 1; }
        [ ! -e "$rt/degraded" ] || exit 4
        step "${name} is deployed: the fleet's part, with its own configuration.nix"
      '';

  export =
    if kind == "legacy" then
      refuse "export" "${name} is described in hosts.json (the first layout): move it to hosts/managed first: fleet migrate"
    else
      writeShellApplication {
        name = "fleet-export-${name}";
        runtimeInputs = [ coreutils ];
        text = ''
          out=""
          while [ $# -gt 0 ]; do
            case "$1" in
              --out) out=$2; shift ;;
              *) echo "fleet: unknown option $1" >&2; exit 2 ;;
            esac
            shift
          done
          [ -n "$out" ] || { echo "usage: fleet export ${name} --out <dir>" >&2; exit 2; }
          mkdir -p "$out"
          # The fleet's files are replaced; the machine's own are written only where it has none.
          rm -rf "$out/fleet"
          cp -r --no-preserve=mode ${export}/fleet "$out/fleet"
          cp --no-preserve=mode ${export}/flake.nix "$out/flake.nix"
          if [ -e ${export}/flake.lock ]; then cp --no-preserve=mode ${export}/flake.lock "$out/flake.lock"; fi
          (cd ${export} && find . -path ./fleet -prune -o -type f ! -path ./flake.nix ! -path ./flake.lock -print) |
            while read -r f; do
              [ -e "$out/$f" ] || { mkdir -p "$out/$(dirname "$f")"; cp --no-preserve=mode "${export}/$f" "$out/$f"; }
            done
          echo "fleet: wrote ${name}'s /etc/nixos in $out (its own files kept where there were some)" >&2
        '';
      };

  hardware =
    if !hasInstallFacts then
      refuse "hardware" "${name} is not installed yet: fleet install records its hardware"
    else
      program "hardware" [ "via" ] ''
        step "Connecting to ${name}"
        fleet-wait "$rt" ${deploy} up 300 || { echo "fleet: ${name} does not answer (fleet connect ${name}, or --via <route>)" >&2; exit 1; }
        step "Recording ${name}'s hardware"
        fleet-on "$rt" ${deploy} nixos-facter > "$rt/facter.json" || { echo "fleet: nixos-facter did not run on ${name} (deploy it once with this release first)" >&2; exit 1; }
        jq -e .hardware "$rt/facter.json" >/dev/null || { echo "fleet: no hardware report" >&2; exit 1; }
        if cmp -s "$rt/facter.json" "$flake/${rel}/facter.json"; then
          echo "    ✓ unchanged since it was recorded" >&2; exit 0
        fi
        cp "$rt/facter.json" "$flake/${rel}/facter.json"
        git -C "$flake" add --intent-to-add -- "$flake/${rel}/facter.json"
        echo "    ✓ recorded ${rel}/facter.json" >&2
        ${
          if withEtc then
            ''
              if fleet-on "$rt" ${deploy} 'test -f /etc/nixos/fleet/machine.json' 2>/dev/null; then
                fleet-on "$rt" ${deploy} 'install -m 644 /dev/stdin /etc/nixos/facter.json' < "$rt/facter.json"
                echo "    ✓ and in /etc/nixos/facter.json on it" >&2
              fi
              step "Next: commit it, then fleet deploy ${name} (or sudo nixos-rebuild switch on it)"
            ''
          else
            ''step "Next: commit it, then fleet deploy ${name}"''
        }
      '';

  fetch =
    if !withEtc then
      refuse "fetch" "${name} is sealed: its folder in the fleet repo already is its whole configuration"
    else
      program "fetch" [ "via" ] ''
        step "Connecting to ${name}"
        fleet-wait "$rt" ${deploy} up 300 || { echo "fleet: ${name} does not answer (fleet connect ${name}, or --via <route>)" >&2; exit 1; }
        fleet-on "$rt" ${deploy} 'test -f /etc/nixos/fleet/machine.json' ||
          { echo "fleet: ${name} has no /etc/nixos from the fleet (or it is linked to a checkout of the repo)" >&2; exit 1; }
        step "Copying its own files from /etc/nixos into ${rel}"
        fleet-on "$rt" ${deploy} 'tar -C /etc/nixos -c --exclude=./fleet --exclude=./flake.nix --exclude=./flake.lock --exclude=./result .' |
          tar -C "$flake/${rel}" -x --no-same-owner --no-same-permissions
        git -C "$flake" add --intent-to-add -- "$flake/${rel}"
        git -C "$flake" status --short -- "${rel}" >&2 || true
        step "Copied: see git diff, then commit (a file deleted on it stays here: delete it too)"
      '';

  image = program "image" [ "out" ] ''
    [ -n "$out" ] || { echo "usage: fleet image ${name} --out <file>" >&2; exit 2; }
    ${authKey (7 * day) true}
    step "Writing the fleet installer image for ${name}"
    fleet-image-identity "$rt" ${name} "$out"
    echo "    wrote $out. It holds ${name}'s keys: keep it safe, delete it after use." >&2
    echo "    1. sudo dd if=$out of=/dev/sdX bs=4M conv=fsync status=progress" >&2
    echo "    2. at the machine: Secure Boot off, stick in, network cable in (or a Wi-Fi from site.json in range), boot the stick once" >&2
    echo "    3. here: fleet install ${name}" >&2
  '';

  connect = program "connect" [ "via" "user" ] ''
    exec "$rt/conn/bin/ssh" -l "''${user:-${if hasInstallFacts then deploy else "root"}}" fleet-target
  '';

  rejoin =
    if !access.tailscale.enable then
      refuse "rejoin" "${name} is not on the tailnet (access.tailscale.enable is off)"
    else
      program "rejoin" [ "via" ] ''
        step "Connecting to ${name}"
        fleet-wait "$rt" ${deploy} up 60 || { echo "fleet: ${name} does not answer: pass --via <a route that is not the tailnet>" >&2; exit 1; }
        if [ "$(fleet-on "$rt" ${deploy} 'tailscale status --json --peers=false' | jq -r .BackendState)" = Running ]; then
          step "${name} is on the tailnet already: nothing to do"
          exit 0
        fi
        ${authKey day false}
        if [ -s "$rt/id/tailscale-auth-key" ]; then
          fleet-on "$rt" ${deploy} "install -D -m 400 /dev/stdin /var/lib/fleet-tailscale/auth-key" < "$rt/id/tailscale-auth-key"
        fi
        # tailscaled first: it still has the network map of its last session, which may refuse the key.
        fleet-on "$rt" ${deploy} "systemctl restart tailscaled.service && systemctl restart tailscaled-autoconnect.service"
        step "${name} is on the tailnet"
      '';

  address =
    if !usesTailcat then
      refuse "address" "${name} uses no Tailcat (access.tailcat.provisioning and fallback are off)"
    else
      program "address" [ ] ''
        cat "$rt/address"
      '';

  bootstrap =
    if !usesTailcat then
      refuse "bootstrap" "${name} uses no Tailcat (access.tailcat.provisioning and fallback are off)"
    else
      program "bootstrap" [ ] ''
        echo "Paste on the machine, as root (needs tailcat), over a private channel: it holds ${name}'s key."
        echo
        echo "umask 077; mkdir -p /root/.fleet-boot && cat > /root/.fleet-boot/key.private.json <<'EOF'"
        cat "$rt/id/tailcat/server.private.json"; echo
        echo "EOF"
        echo "tailcat serve --key=/root/.fleet-boot/key.private.json --allow=$(paste -sd, "$rt/id/tailcat/allow") --ssh-authorized-keys='$(cat "$rt/id/provision_key.pub")' ssh -- /bin/sh -lc '\''${SSH_ORIGINAL_COMMAND:-exec /bin/sh -il}'"
        echo
        echo "Then, here: fleet install ${name}"
      '';
}
