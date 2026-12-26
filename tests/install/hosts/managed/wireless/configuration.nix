{ modulesPath, ... }:
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
    ../../../control.nix
  ];
  boot.kernelParams = [ "console=ttyS0" ];
  boot.loader.timeout = 1;
  documentation.enable = false;
}
