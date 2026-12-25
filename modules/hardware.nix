# Hardware is configured from a report, not by hand.
#
# Each host has a `facter.json` produced by `nixos-facter` while the machine is being
# installed. NixOS's built-in `hardware.facter` module then handles, per machine:
# CPU microcode (AMD/Intel), firmware, storage/network/Bluetooth/camera drivers, initrd
# modules and AMD graphics. It deliberately does NOT enable the proprietary Nvidia
# driver, so this file does that, reading the same report.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  report = config.hardware.facter.report;
  cards = report.hardware.graphics_card or [ ];

  # PCI vendor IDs as facter reports them (decimal).
  isNvidia = c: (c.vendor.value or 0) == 4318; # 0x10de
  isIntel = c: (c.vendor.value or 0) == 32902; # 0x8086

  nvidiaCards = lib.filter isNvidia cards;
  hasNvidia = nvidiaCards != [ ];
  hasIntelGpu = lib.any isIntel cards;

  # NVIDIA PCI device IDs: Turing (RTX 20 / GTX 16) and newer start at 0x1e00. Those
  # work with the current driver and its open kernel modules. Maxwell/Pascal/Volta
  # (GTX 750 to GTX 10-series, 0x1340-0x1dff) were dropped from the current driver and
  # need the 580 legacy branch. Anything older (Kepler and before) is left on nouveau.
  deviceOf = c: c.device.value or 0;
  supportedByProprietary = c: deviceOf c >= 4928; # 0x1340
  modern = c: deviceOf c >= 7680; # 0x1e00

  useProprietary = hasNvidia && lib.all supportedByProprietary nvidiaCards;
  allModern = lib.all modern nvidiaCards;
in
{
  config = lib.mkMerge [
    {
      # A host without a hardware report would boot with guessed hardware. Refuse instead.
      assertions = [
        {
          assertion = config.hardware.facter.report != { };
          message = ''
            No hardware report for this host. Generate hosts/<name>/facter.json with
            nixos-anywhere --generate-hardware-config nixos-facter (see README).
          '';
        }
      ];
    }

    # ── Nvidia, auto-selected from the report ──────────────────────────────
    (lib.mkIf useProprietary {
      services.xserver.videoDrivers = [ "nvidia" ]; # loads the driver, with or without a desktop
      hardware.graphics.enable = lib.mkDefault true; # its libraries: CUDA on a server needs them too
      hardware.nvidia = {
        modesetting.enable = true; # required for Wayland
        open = lib.mkDefault allModern;
        nvidiaSettings = false;
        package = lib.mkDefault (
          if allModern then
            config.boot.kernelPackages.nvidiaPackages.stable
          else
            config.boot.kernelPackages.nvidiaPackages.legacy_580
        );
      };
      # Only the Nvidia driver packages are unfree; see apps.nix for the full allow-list.
    })

    # ── Intel: hardware video encode/decode for OBS and the browser ────────
    (lib.mkIf hasIntelGpu {
      hardware.graphics.extraPackages = [ pkgs.intel-media-driver ];
    })
  ];
}
