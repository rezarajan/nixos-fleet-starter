# What an SSH session over Tailcat runs (`tailcat serve ... ssh -- <this>`). tailcat starts
# its sessions with a fixed PATH (/usr/bin, /bin, ...) that NixOS does not have, so each one
# logs in first: a login shell, or the client's command (nix copy, fleet's steps) in one.
{ writeShellScript, bash }:
writeShellScript "fleet-tailcat-login" ''
  exec ${bash}/bin/bash -l ''${SSH_ORIGINAL_COMMAND:+-c "$SSH_ORIGINAL_COMMAND"}
''
