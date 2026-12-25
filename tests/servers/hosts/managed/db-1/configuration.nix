# Two disks, mirrored (disk.layout = "custom"), and a secret only this machine can decrypt.
{ config, hostSecretsFile, ... }:
let
  mirrored = device: {
    type = "disk";
    inherit device;
    content = {
      type = "gpt";
      partitions = {
        boot = {
          size = "1G";
          type = "EF00";
          content = {
            type = "mdraid";
            name = "boot";
          };
        };
        root = {
          size = "100%";
          content = {
            type = "mdraid";
            name = "root";
          };
        };
      };
    };
  };
in
{
  disko.devices.disk = {
    a = mirrored "/dev/disk/by-id/disk-a";
    b = mirrored "/dev/disk/by-id/disk-b";
  };
  disko.devices.mdadm = {
    boot = {
      type = "mdadm";
      level = 1;
      metadata = "1.0";
      content = {
        type = "filesystem";
        format = "vfat";
        mountpoint = "/boot";
        mountOptions = [ "umask=0077" ];
      };
    };
    root = {
      type = "mdadm";
      level = 1;
      content = {
        type = "filesystem";
        format = "ext4";
        mountpoint = "/";
      };
    };
  };
  # Either disk boots alone: the loader goes where firmware looks by itself, as a firmware entry
  # would name one of the two.
  boot.loader.efi.canTouchEfiVariables = false;
  boot.swraid.mdadmConf = "MAILADDR root";

  services.postgresql.enable = true;
  sops.secrets.db-password = {
    sopsFile = hostSecretsFile;
    owner = config.services.postgresql.superUser;
  };
}
