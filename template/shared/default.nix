# Your own NixOS configuration for every machine: packages, services, anything NixOS can do.
# (The fleet's own settings are changed with `fleet set`. One machine's own configuration is its
# configuration.nix.) Something the fleet template sets differently: lib.mkForce wins over it.
{ pkgs, ... }:
{
  # environment.systemPackages = [ pkgs.htop ];
}
