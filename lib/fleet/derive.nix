# fleet-derive: every per-machine key from the fleet seed (see derive.py).
{ writers, python3Packages }:
writers.writePython3Bin "fleet-derive" {
  libraries = [ python3Packages.cryptography ];
  flakeIgnore = [ "E501" ];
} (builtins.readFile ./derive.py)
