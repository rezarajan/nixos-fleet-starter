# The ProxyCommand every `fleet` connection uses: tries each route in a routes file, in
# order, and relays the SSH connection over the first one that answers.
#
#   fleet-connect <routes-file>      lines:  tcp <host> <port>  |  tailcat <address> <client-key>
{
  writeShellApplication,
  socat,
  tailcat,
  coreutils,
}:
writeShellApplication {
  name = "fleet-connect";
  runtimeInputs = [
    socat
    tailcat
    coreutils
  ];
  text = ''
    # Routes on fd 3: stdin/stdout stay the SSH connection for the exec'd relay.
    while read -r kind a b <&3; do
      case "$kind" in
        tcp)
          # A real SSH greeting, not just a TCP connect: Tailscale accepts TCP to an offline
          # peer. Kept short: callers like nixos-anywhere allow 10s for the whole connection.
          if [ "$(timeout 5 socat -T 1 -u "TCP:$a:$b,connect-timeout=3" - 2>/dev/null | head -c 4)" = SSH- ]; then
            echo "[fleet] via $a:$b" >&2
            exec socat - "TCP:$a:$b"
          fi ;;
        tailcat)
          if tailcat --key="$b" ping --timeout=4s "$a" >/dev/null 2>&1; then
            echo "[fleet] via Tailcat" >&2
            exec tailcat --key="$b" "$a" 22
          fi ;;
      esac
    done 3< "$1"
    echo "[fleet] no route to the machine answered" >&2
    exit 255
  '';
}
