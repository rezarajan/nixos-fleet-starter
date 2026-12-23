# On every machine: `fleet-hardware`, which records the machine's hardware again after you
# change it (a new GPU, more RAM, another disk), where its configuration is built from:
#
#   /etc/nixos/facter.json                  its /etc/nixos from the fleet (not sealed, or local)
#   /etc/nixos/hosts/*/<name>/facter.json   /etc/nixos linked to a checkout of the fleet repo
#
# Then `sudo nixos-rebuild switch`. A sealed machine has neither: from the fleet repo,
# `fleet hardware <name>` records it there (it runs nixos-facter on the machine).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  name = config.networking.hostName;
  fleetHardware = pkgs.writeShellApplication {
    name = "fleet-hardware";
    runtimeInputs = [
      pkgs.nixos-facter
      pkgs.coreutils
      pkgs.jq
      pkgs.diffutils
    ];
    text = ''
      [ "$(id -u)" = 0 ] || { echo "fleet-hardware: run it as root: sudo fleet-hardware" >&2; exit 1; }
      to=""
      if [ -f /etc/nixos/fleet/machine.json ]; then
        to=/etc/nixos/facter.json
      else
        for d in /etc/nixos/hosts/managed/${name} /etc/nixos/hosts/local/${name} /etc/nixos/hosts/${name}; do
          if [ -d "$d" ]; then to=$d/facter.json; break; fi
        done
      fi
      if [ -z "$to" ]; then
        echo "fleet-hardware: ${name} is sealed (no /etc/nixos of its own): from the fleet repo, run fleet hardware ${name}" >&2
        exit 1
      fi
      new=$(mktemp); trap 'rm -f "$new"' EXIT
      nixos-facter > "$new"
      jq -e .hardware "$new" >/dev/null || { echo "fleet-hardware: nixos-facter gave no hardware report" >&2; exit 1; }
      if cmp -s "$new" "$to"; then echo "fleet-hardware: unchanged ($to)" >&2; exit 0; fi
      # The previous report is kept outside the configuration, so that it is not copied along.
      prev=/var/lib/fleet-hardware/facter.json.previous kept=""
      if [ -f "$to" ]; then install -D -m 644 "$to" "$prev" && kept=" (the previous one: $prev)"; fi
      install -m 644 "$new" "$to"
      echo "fleet-hardware: recorded $to$kept" >&2
      echo "Next: sudo nixos-rebuild switch" >&2
      case $to in /etc/nixos/hosts/*) echo "then commit it in the fleet repo" >&2 ;; *) ;; esac
    '';
  };
in
{
  environment.systemPackages = [
    fleetHardware
    pkgs.nixos-facter # `fleet hardware <name>`, from the fleet repo, runs it here
  ];
}
