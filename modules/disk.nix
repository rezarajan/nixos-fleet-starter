# The disk layout (disko), on machines this repo partitions (fleet.disk.manage). The disk is
# fleet.disk.device, or else chosen from the hardware report. With fleet.disk.layout = "custom"
# the layout is the machine's own disko.devices (in its configuration.nix) instead: `fleet
# install` partitions with that, and only the boot loader stays the fleet's.
{ config, lib, ... }:
let
  cfg = config.fleet.disk;
  standard = cfg.manage && cfg.layout == "standard";
  device = if cfg.device != null then cfg.device else autoDevice;

  # ── Choosing the disk from the hardware report ──────────────────────────────
  # The machine's internal disks (not USB, so not the stick it may have booted from). The
  # largest one wins; a tie is an error, because guessing which disk to erase is not okay.
  reportDisks = config.hardware.facter.report.hardware.disk or [ ];
  sizeOf =
    d:
    let
      r = lib.findFirst (x: (x.type or "") == "size" && (x.unit or "") == "sectors") null (
        d.resources or [ ]
      );
    in
    if r == null then 0 else r.value_1 * (r.value_2 or 512);
  internal = lib.filter (
    d: !(lib.hasInfix "/usb" (d.sysfs_device_link or "")) && sizeOf d > 0
  ) reportDisks;
  # Prefer a stable /dev/disk/by-id/ name (not the wwn-/eui aliases), else the kernel name.
  pathOf =
    d:
    let
      names = d.unix_device_names or [ ];
      byId = lib.sort lib.lessThan (
        lib.filter (
          n: lib.hasPrefix "/dev/disk/by-id/" n && !(lib.hasInfix "/wwn-" n) && !(lib.hasInfix "-eui." n)
        ) names
      );
      kernel = lib.filter (n: !(lib.hasPrefix "/dev/disk/" n)) names;
    in
    if byId != [ ] then
      lib.head byId
    else if kernel != [ ] then
      lib.head kernel
    else
      null;
  largest = lib.foldl' (m: d: if sizeOf d > m then sizeOf d else m) 0 internal;
  biggest = lib.filter (d: sizeOf d == largest) internal;
  autoDevice = if lib.length biggest == 1 then pathOf (lib.head biggest) else null;
  candidates = lib.concatMapStringsSep ", " (
    d: "${toString (pathOf d)} (${toString (sizeOf d / 1000000000)} GB)"
  ) internal;
  mountOpts = [
    "compress=zstd"
    "noatime"
  ];

  # The partitions that come before the encrypted one.
  bootPartitions =
    if cfg.bootMode == "uefi" then
      {
        ESP = {
          size = "1G";
          type = "EF00";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };
      }
    else
      {
        bios = {
          size = "1M";
          type = "EF02"; # where the BIOS loader keeps its second stage on a GPT disk (partition 1)
        };
        boot = {
          size = "1G";
          content = {
            type = "filesystem";
            # Limine and systemd-boot read FAT only; GRUB keeps ext4.
            format = if config.fleet.boot.loader == "grub" then "ext4" else "vfat";
            mountpoint = "/boot";
            mountOptions = if config.fleet.boot.loader == "grub" then [ "defaults" ] else [ "umask=0077" ];
          };
        };
      };

  # Subvolumes, shared by the encrypted and unencrypted layouts.
  btrfsLayout = {
    type = "btrfs";
    extraArgs = [ "-f" ];
    subvolumes = {
      "@" = {
        mountpoint = "/";
        mountOptions = mountOpts;
      };
      "@home" = {
        mountpoint = "/home";
        mountOptions = mountOpts;
      };
      # Snapper keeps its snapshots of /home here.
      "@home-snapshots" = {
        mountpoint = "/home/.snapshots";
        mountOptions = mountOpts;
      };
      "@nix" = {
        mountpoint = "/nix";
        mountOptions = mountOpts;
      };
      "@log" = {
        mountpoint = "/var/log";
        mountOptions = mountOpts;
      };
    };
  };
in
{
  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = !standard || device != null;
          message =
            if internal == [ ] then
              "No internal disk in this machine's hardware report. Set disk.device, or disk.manage = false for an existing install."
            else
              "Cannot choose the disk to erase: several disks share the largest size (${candidates}). Set disk.device for this machine.";
        }
        {
          assertion = !(cfg.manage && cfg.layout == "custom") || config.disko.devices.disk != { };
          message = "disk.layout is \"custom\", but this machine declares no disko.devices.disk: describe its disks in its configuration.nix.";
        }
      ];
    }

    (lib.mkIf standard {
      disko.devices.disk.main = {
        type = "disk";
        inherit device;
        content = {
          type = "gpt";
          partitions =
            bootPartitions
            // (
              if cfg.encrypt then
                {
                  luks = {
                    size = "100%";
                    content = {
                      type = "luks";
                      name = "cryptroot";
                      # Only read at install time (nixos-anywhere --disk-encryption-keys). Never stored.
                      passwordFile = "/tmp/luks-passphrase";
                      settings = {
                        allowDiscards = true;
                        # Unlock with the TPM when one is enrolled; otherwise (or if it fails) ask
                        # for the passphrase. See README, "Enroll the TPM".
                        crypttabExtraOpts = [
                          "tpm2-device=auto"
                          "tries=3"
                        ];
                      };
                      content = btrfsLayout;
                    };
                  };
                }
              else
                {
                  root = {
                    size = "100%";
                    content = btrfsLayout;
                  };
                }
            );
        };
      };
    })
  ];
}
