# The bootloader, on machines this repo partitioned (disk.manage).
#
#   boot.loader = "limine"        default: one loader for UEFI and legacy BIOS
#               = "systemd-boot"  UEFI only
#               = "grub"          UEFI or legacy BIOS
#
# The loader is part of the disk layout (Limine and systemd-boot need a FAT /boot), so it is
# fixed when a machine is installed: `fleet install` records it in hosts/<name>/install.json,
# and an installed machine keeps that loader even if the fleet default changes. To switch a
# machine to another loader, reinstall it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.fleet.boot;
  disk = config.fleet.disk;
  uefi = disk.bootMode == "uefi";
in
{
  config = lib.mkIf disk.manage (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = cfg.loader != "systemd-boot" || uefi;
            message = "boot.loader = \"systemd-boot\" needs UEFI, but this machine boots with legacy BIOS. Use \"limine\" or \"grub\".";
          }
          {
            assertion =
              cfg.loader != "systemd-boot" || !lib.hasPrefix "/dev/md" (config.fileSystems."/boot".device or "");
            message = "/boot is on a mirror (mdadm), where systemd-boot does not install. Use boot.loader = \"limine\", with boot.loader.efi.canTouchEfiVariables = false in its configuration.nix.";
          }
          {
            assertion = uefi || pkgs.stdenv.hostPlatform.isx86;
            message = "disk.bootMode is \"bios\", which only x86 machines have: an ARM machine boots with UEFI.";
          }
        ];
        # The boot menu is the "undo button": keep the last 10 generations.
        boot.loader.efi.canTouchEfiVariables = lib.mkIf uefi (lib.mkDefault true);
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
          biosDevice = lib.mkIf (!uefi && disk.layout == "standard") config.disko.devices.disk.main.device;
          partitionIndex = lib.mkIf (!uefi && disk.layout == "standard") 1;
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
