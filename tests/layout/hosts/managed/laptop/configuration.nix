# This machine's own NixOS configuration: add to it as on any NixOS machine.
# The fleet's settings for it (people, Wi-Fi, how it is reached) are kept in the fleet repo.
{ ... }:
{
  imports = [
    ./hardware-configuration.nix
    ./extra.nix
  ];
}
