{
  description = "My workstation fleet (private): machines, users and secrets";

  # The fleet template: modules, installer and the `fleet` command. `nix flake update`, then
  # `nix flake check`, takes its changes (or `fleet update`); this file stays as it is.
  inputs.fleet.url = "github:rezarajan/nixos-fleet-starter";

  # site.json, hosts.json, hosts/ and secrets/ are read from here.
  outputs = { fleet, ... }: fleet.lib.mkFleet { root = ./.; };
}
