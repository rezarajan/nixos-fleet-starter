# fleet-record <rt> <flake> <host> <release> <loader>: what `fleet install` learns from the
# machine, written into the fleet repo (so Nix can build it):
#   hosts/<host>/facter.json    its hardware, read once by nixos-facter (kept if present)
#   hosts/<host>/install.json   the NixOS release and boot loader it is installed with
{
  writeShellApplication,
  coreutils,
  jq,
  git,
  fleet-on,
}:
writeShellApplication {
  name = "fleet-record";
  runtimeInputs = [
    coreutils
    jq
    git
    fleet-on
  ];
  text = ''
    rt=$1 flake=$2 host=$3 release=$4 loader=$5
    dir=$flake/hosts/$host
    mkdir -p "$dir"
    if [ ! -f "$dir/facter.json" ]; then
      fleet-on "$rt" root nixos-facter > "$dir/facter.json.tmp"
      jq -e .hardware "$dir/facter.json.tmp" >/dev/null || { echo "fleet: no hardware report" >&2; exit 1; }
      mv "$dir/facter.json.tmp" "$dir/facter.json"
      echo "    ✓ recorded hosts/$host/facter.json" >&2
    fi
    jq -n --arg r "$release" --arg l "$loader" '{stateVersion: $r, bootLoader: $l}' > "$dir/install.json"
    echo "    ✓ recorded hosts/$host/install.json (NixOS $release, $loader)" >&2
    # Flakes only see files git knows about (jj does not add new files to git's index).
    git -C "$flake" add --intent-to-add -- "$dir/facter.json" "$dir/install.json"
  '';
}
