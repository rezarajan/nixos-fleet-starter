# The bootloader, on machines this repo partitioned (machine.disk.manage = true).
#
#   machine.boot.loader = "limine"        default: one loader for UEFI and legacy BIOS
#                       = "systemd-boot"  UEFI only
#                       = "grub"          UEFI or legacy BIOS
#
# The loader is part of the disk layout (Limine and systemd-boot need a FAT /boot), so it is
# fixed when a machine is installed: `fleet install` records it in hosts/<name>/install.json,
# and an installed machine keeps that loader even if the fleet default changes. To switch a
# machine to another loader, reinstall it.
{ config, lib, ... }:
let
  cfg = config.machine.boot;
  disk = config.machine.disk;
  uefi = disk.bootMode == "uefi";
in
{
  options.machine.boot.loader = lib.mkOption {
    type = lib.types.enum [ "limine" "systemd-boot" "grub" ];
    default = "limine";
    description = ''
      The bootloader. Limine boots both UEFI and legacy-BIOS machines from a FAT /boot.
      Fixed at install time: an installed machine keeps the loader recorded in its
      install.json.
    '';
  };

  config = lib.mkIf disk.manage (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = cfg.loader != "systemd-boot" || uefi;
            message = "machine.boot.loader = \"systemd-boot\" needs UEFI, but this machine boots with legacy BIOS. Use \"limine\" or \"grub\".";
          }
        ];
        # The boot menu is the "undo button": keep the last 10 generations.
        boot.loader.efi.canTouchEfiVariables = lib.mkIf uefi true;
      }

      (lib.mkIf (cfg.loader == "limine") {
        boot.loader.limine = {
          enable = true;
          maxGenerations = 10;
          enableEditor = false; # no kernel-command-line editing at the boot menu
          efiSupport = uefi;
          biosSupport = !uefi;
          # Legacy BIOS on GPT: stage 1 in the disk's first sector, stage 2 in the
          # 1 MB BIOS boot partition (partition 1, see disk.nix).
          biosDevice = lib.mkIf (!uefi) disk.device;
          partitionIndex = lib.mkIf (!uefi) 1;
        };
      })

      (lib.mkIf (cfg.loader == "systemd-boot") {
        boot.loader.systemd-boot = {
          enable = true;
          editor = false;
          configurationLimit = 10;
        };
      })

      (lib.mkIf (cfg.loader == "grub") {
        # disko adds the target disk to grub.devices from the BIOS boot partition.
        boot.loader.grub = {
          enable = true;
          configurationLimit = 10;
          efiSupport = uefi;
          device = lib.mkIf uefi "nodev";
        };
      })
    ]
  );
}
