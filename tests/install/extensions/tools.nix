# This fleet's own extension: it is offered, and layered, as the ones the factory comes with.
{ pkgs, ... }:
{
  environment.systemPackages = [ pkgs.hello ];
}
