# A web server: only what it needs, and nothing from the desktop.
{ ... }:
{
  services.nginx.enable = true;
  networking.firewall.allowedTCPPorts = [ 80 ];
}
