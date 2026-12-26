# fleet machines [--json]: the machines in maintenance mode on your tailnet, which wait to be installed:
# started from an image for any machine (`fleet image --any`), or from one machine's own image. What
# each one is, it says itself, over SSH.
{
  writeShellApplication,
  coreutils,
  jq,
  openssh,
  tailscale,
  fleet-session,
}:
writeShellApplication {
  name = "fleet-machines";
  runtimeInputs = [
    coreutils
    jq
    openssh
    fleet-session
  ];
  text = ''
    flake=''${FLEET_FLAKE:-$PWD}
    rt=$(mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/fleet.XXXXXX")
    trap 'rm -rf "$rt"' EXIT
    # This computer's own Tailscale, whose version matches its daemon; else one from Nix.
    ts=$(command -v tailscale || echo ${tailscale}/bin/tailscale)
    "$ts" status --json >"$rt/tailnet" 2>/dev/null ||
      { echo "fleet: this computer is not on a tailnet, and that is where they are looked for" >&2; exit 1; }
    jq -r '.Peer // {} | .[] | select(.DNSName | startswith("maintenance-")) | [(.DNSName | split(".")[0]), .TailscaleIPs[0]] | @tsv' "$rt/tailnet" >"$rt/list"
    fleet-session "$rt" "$flake" _any 1 1 0 ""
    : >"$rt/all"
    while IFS=$'\t' read -r name ip; do
      timeout 30 ssh -i "$rt/id/provision_key" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o LogLevel=ERROR -o BatchMode=yes -o ConnectTimeout=10 "root@$ip" fleet-maintenance status </dev/null 2>/dev/null >"$rt/one" || echo '{}' >"$rt/one"
      jq -c --arg name "$name" --arg ip "$ip" '{name: $name, ip: $ip, status: .}' "$rt/one" >>"$rt/all"
    done <"$rt/list"
    if [ "''${1:-}" = --json ]; then jq -s . "$rt/all"; exit 0; fi
    if [ ! -s "$rt/all" ]; then
      echo "No machine is waiting. Start one from an image: fleet image --any --out <file>"
      exit 0
    fi
    jq -r '
      def gb: . / 1e9 | round | tostring + " GB";
      "\(.name)  \(.ip)",
      (.status | if .hardware then
        "    \(.hardware.model), \(.hardware.cpu) (\(.hardware.cores)), \(.hardware.memory | gb), \(.hardware.arch)",
        (.hardware.disks[]? | "    \(.name)  \(.model)  \(.size | gb)"),
        (if .install.host then "    \(.install.stage): \(.install.host)" else empty end)
      else "    does not answer (switched off? then it can be deleted from the tailnet)" end)' "$rt/all"
    echo
    echo "To make one of them a machine of your fleet: fleet install <host> --via tailscale:<name>"
  '';
}
