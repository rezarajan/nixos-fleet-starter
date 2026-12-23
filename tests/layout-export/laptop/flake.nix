# This machine's flake: `sudo nixos-rebuild switch` builds it. Written by fleet, as are
# flake.lock and fleet/; change configuration.nix and hardware-configuration.nix.
{
  inputs.fleet.url = "github:rezarajan/nixos-fleet-starter";
  outputs = { fleet, ... }: fleet.lib.mkMachine { root = ./.; };
}
