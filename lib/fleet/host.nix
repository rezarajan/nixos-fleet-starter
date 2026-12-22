# One machine's `fleet` programs, built from its evaluated configuration. Everything that
# depends on the config is decided here, by Nix: which access paths to set up and verify,
# the system and disk script to install, the deploy user, the Tailcat region and key
# generations. Each program is a short, straight list of the steps in this directory.
#
#   install   connect, switch to the fleet installer, record its hardware, then `finish`
#   finish    (second half of install: needs the recorded hardware, so it is built after)
#   adopt     connect, install identity, activate with test, verify, switch, clean up
#   image     USB stick image carrying this machine's identity
#   connect   a shell, over whichever route answers
#   address   its Tailcat address
#   bootstrap a command to paste on it, serving its own Tailcat address
{
  lib,
  writeShellApplication,
  coreutils,
  nix,
  nixos-anywhere,
  steps,
  system,
  name,
  config,
  freshLoader,
  hasInstallFacts,
}:
let
  inherit (config.fleet) access;
  tc = access.tailcat;
  usesTailcat = tc.provisioning || tc.fallback;
  deploy = config.fleet.deployUser;
  bool = b: if b then "1" else "0";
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
  };
  # Parses exactly the options a program declares; anything else is an error.
  parseOptions =
    opts:
    let
      arm = o: if optionSpecs.${o}.value then "--${o}) ${o}=$2; shift ;;" else "--${o}) ${o}=yes ;;";
    in
    if opts == [ ] then
      ''
        via=""
        [ $# -eq 0 ] || { echo "fleet: unexpected argument $1" >&2; exit 2; }
      ''
    else
      ''
        via=""
        ${lib.concatMapStrings (o: "${o}=${lib.escapeShellArg optionSpecs.${o}.default}\n") (
          lib.remove "via" opts
        )}
        while [ $# -gt 0 ]; do
          case "$1" in
            ${lib.concatMapStringsSep "\n      " arm opts}
            *) echo "fleet: unknown option $1" >&2; exit 2 ;;
          esac
          shift
        done
      '';

  # Shared opening of every program: its options, a RAM folder for this run's keys, and the
  # session (keys derived, routes: --via, then the tailnet name, then the Tailcat address).
  session = opts: ''
    flake=''${FLEET_FLAKE:-$PWD}
    ${parseOptions opts}
    rt=$(mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/fleet.XXXXXX")
    trap 'rm -rf "$rt"' EXIT
    step() { echo "==> $*" >&2; }
    fleet-session "$rt" "$flake" ${name} ${toString config.fleet.identity.generation} \
      ${toString tc.generation} ${if usesTailcat then toString tc.region else "0"} \
      ${lib.escapeShellArg (lib.concatStringsSep "," tc.allowedClients)} \
      ''${via:+"$via"} tailscale:${name}
  '';

  program =
    cmd: opts: text:
    writeShellApplication {
      name = "fleet-${cmd}-${name}";
      runtimeInputs = steps ++ [
        coreutils
        nix
        nixos-anywhere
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
      ${bool (access.ssh.enable && access.ssh.lan)} ${bool (!access.remote)} || keep
  '';
  clean = ''
    step "Removing provisioning access"
    fleet-cleanup "$rt" ${deploy}
  '';
  verifyThenClean = verify + clean;
in
{
  install =
    if !config.fleet.disk.manage then
      refuse "install" "${name} keeps its disks (disk.manage = false): use fleet adopt"
    else if cpu != "x86_64" then
      refuse "install" "the fleet installer is x86_64 only, and ${name} is ${cpu}: install NixOS on it by hand, then fleet adopt"
    else
      program "install" [ "via" "wait" "yes" ] ''
        ${guards}
        step "Connecting to ${name}"
        fleet-wait "$rt" root up "$wait" || { echo "fleet: nothing answered (fleet image, or --via <route>)" >&2; exit 1; }
        arch
        confirm "This ERASES the disk of the machine reached above and installs ${name}."
        ${lib.optionalString config.fleet.disk.encrypt passphrase}
        step "Switching ${name} to the fleet installer"
        fleet-switch "$rt" ${name}
        step "Recording ${name}'s hardware"
        fleet-record "$rt" "$flake" ${name} ${lib.trivial.release} ${freshLoader}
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
      step "Installing ${name} on ${config.disko.devices.disk.main.device} (${config.fleet.boot.loader})"
      PATH="$rt/conn/bin:$PATH" nixos-anywhere --phases disko,install \
        --store-paths ${config.system.build.diskoScript} ${config.system.build.toplevel} \
        ${lib.optionalString config.fleet.disk.encrypt ''--disk-encryption-keys /tmp/luks-passphrase "$rt/disk-passphrase" \''}
        --extra-files "$rt/extra" -i "$rt/id/provision_key" --target-host root@fleet-target
      step "Handing over and rebooting"
      fleet-handover "$rt" ${bool access.tailscale.enable} ${bool tc.provisioning}
      fleet-wait "$rt" ${deploy} gone 120 || true
      fleet-wait "$rt" ${deploy} up 900 || keep
      if fleet-on "$rt" ${deploy} 'test -e /etc/fleet-installer' 2>/dev/null; then
        echo "fleet: it booted the installer again: remove the USB stick or put the disk first" >&2; keep
      fi
      ${verifyThenClean}
      step "${name} is installed and reachable as configured"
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
        step "Installing ${name}'s identity"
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
        ${clean}
        step "${name} adopted and reachable as configured"
      '';

  image = program "image" [ "out" ] ''
    [ -n "$out" ] || { echo "usage: fleet image ${name} --out <file>" >&2; exit 2; }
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
