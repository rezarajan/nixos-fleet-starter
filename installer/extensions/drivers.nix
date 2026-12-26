# Every driver and firmware file there is, for hardware the image otherwise does not know: an
# unusual network or storage card. Large.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  system.modulesTree = lib.mkOverride 40 [
    (lib.getOutput "modules" config.boot.kernelPackages.kernel)
  ];
  hardware.firmware = [ pkgs.linux-firmware ];
}
