{ config, lib, ... }:
let
  cfg = config.machine.disk;

  # ── Choosing the disk from the hardware report ──────────────────────────────
  # The machine's internal disks (not USB, so not the stick it may have booted from). The
  # largest one wins; a tie is an error, because guessing which disk to erase is not okay.
  reportDisks = config.hardware.facter.report.hardware.disk or [ ];
  sizeOf =
    d:
    let
      r = lib.findFirst (x: (x.type or "") == "size" && (x.unit or "") == "sectors") null (d.resources or [ ]);
    in
    if r == null then 0 else r.value_1 * (r.value_2 or 512);
  internal = lib.filter (d: !(lib.hasInfix "/usb" (d.sysfs_device_link or "")) && sizeOf d > 0) reportDisks;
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
    if byId != [ ] then lib.head byId else if kernel != [ ] then lib.head kernel else null;
  largest = lib.foldl' (m: d: if sizeOf d > m then sizeOf d else m) 0 internal;
  biggest = lib.filter (d: sizeOf d == largest) internal;
  autoDevice = if lib.length biggest == 1 then pathOf (lib.head biggest) else null;
  candidates = lib.concatMapStringsSep ", " (d: "${toString (pathOf d)} (${toString (sizeOf d / 1000000000)} GB)") internal;
  mountOpts = [ "compress=zstd" "noatime" ];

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
            format = if config.machine.boot.loader == "grub" then "ext4" else "vfat";
            mountpoint = "/boot";
            mountOptions = if config.machine.boot.loader == "grub" then [ "defaults" ] else [ "umask=0077" ];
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
  options.machine.disk = {
    manage = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Whether this repo partitions and formats the disk (the normal case: a fresh install
        with nixos-anywhere). Set to false for a machine that already runs NixOS and keeps
        its disks: the host then supplies its own `hardware-configuration.nix` (filesystems,
        LUKS) and bootloader, and the snapshot/scrub settings that depend on this layout
        are left off.
      '';
    };

    encrypt = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Encrypt the root filesystem with LUKS. A machine that is encrypted without a TPM
        enrolled waits for the passphrase at the console on every boot, so it cannot restart
        by itself or be installed with nobody present. Set this to false for a machine that
        is only ever reached remotely (typically a VM, whose disk the hypervisor protects).
        Physical machines should keep it on and enroll the TPM (README, step e).
      '';
    };

    bootMode = lib.mkOption {
      type = lib.types.enum [ "uefi" "bios" ];
      default = if config.hardware.facter.detected.uefi.supported then "uefi" else "bios";
      defaultText = lib.literalExpression ''"uefi" if the hardware report says the machine booted via UEFI, else "bios"'';
      description = ''
        How the machine boots. Detected from the hardware report (taken while booted from the
        installer), so a legacy-BIOS PC or VM gets a BIOS layout automatically. Set it by hand
        only to override that.

        "uefi": EFI system partition and systemd-boot.
        "bios": GPT with a BIOS boot partition and GRUB. GRUB cannot read an encrypted /boot,
        so /boot is a small unencrypted partition; the root filesystem stays encrypted.
      '';
    };

    device = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = autoDevice;
      defaultText = lib.literalExpression "the largest internal disk in the hardware report";
      example = "/dev/disk/by-id/nvme-Samsung_SSD_970_EVO_Plus_500GB_S4EVNX0N123456";
      description = ''
        The disk to wipe and install onto (only used when `manage` is true). Prefer a stable
        /dev/disk/by-id/ path: /dev/sda and /dev/nvme0n1 can change order between boots.
      '';
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = !cfg.manage || cfg.device != null;
          message =
            if internal == [ ] then
              "No internal disk in this machine's hardware report. Set machine.disk.device, or machine.disk.manage = false for an existing install."
            else
              "Cannot choose the disk to erase: several disks share the largest size (${candidates}). Set machine.disk.device for this host.";
        }
      ];
    }

    (lib.mkIf cfg.manage {
      disko.devices.disk.main = {
        type = "disk";
        device = cfg.device;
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
                        crypttabExtraOpts = [ "tpm2-device=auto" "tries=3" ];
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
