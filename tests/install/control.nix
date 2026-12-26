# The test's own control server, instead of Tailscale's: for the installer and the machines.
{ pkgs, ... }:
{
  services.tailscale.extraUpFlags = [ "--login-server=https://control.test" ];
  security.pki.certificateFiles = [ "${import ./cert.nix pkgs}/cert.pem" ];
}
