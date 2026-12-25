# stored FILE NAME: whether a secret is in a sops file. sops encrypts the values and leaves the
# names readable, so Nix can tell without a key. FILE may be null, or not exist.
{ lib }:
file: name:
file != null
&& builtins.pathExists file
&& lib.any (lib.hasPrefix "${name}:") (lib.splitString "\n" (builtins.readFile file))
