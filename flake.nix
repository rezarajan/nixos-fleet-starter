{
  description = "My workstation fleet (private): machines, users and secrets";

  inputs = {
    # The fleet template: modules, installer and the `fleet` command. Pin it like any
    # other input; `nix flake update fleet` picks up template changes.
    fleet.url = "github:rezarajan/nixos-config-for-office-workstation";
  };

  outputs =
    { fleet, ... }:
    fleet.lib.mkFleet {
      site = import ./site.nix;
      hosts = import ./hosts.nix; # the machines
      hostsDir = ./hosts; # what `fleet install` records about each machine
      secretsFile = ./secrets/common.yaml;
    };
}
