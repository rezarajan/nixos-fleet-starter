# ZFS, for a machine whose own disk layout uses it. Brings the newest kernel ZFS works with.
{ lib, pkgs, ... }:
{
  boot.supportedFilesystems.zfs = true;
  boot.kernelPackages =
    let
      works =
        name: k:
        builtins.match "linux_[0-9]+_[0-9]+" name != null
        && (builtins.tryEval k).success
        && !(k.${pkgs.zfs.kernelModuleAttribute}.meta.broken or true);
    in
    lib.last (
      lib.sort (a: b: lib.versionOlder a.kernel.version b.kernel.version) (
        lib.attrValues (lib.filterAttrs works pkgs.linuxKernel.packages)
      )
    );
  networking.hostId = "8425e349";
}
