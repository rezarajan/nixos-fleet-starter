# Shared by every machine of the fleet, wherever it is built (and in its /etc/nixos as fleet/shared).
{ pkgs, ... }:
{
  environment.systemPackages = [ pkgs.hello ];
}
