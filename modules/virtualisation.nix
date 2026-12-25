# Running as a virtual machine. Detected from the facter report, so the same host
# definition works on real hardware and in a VM, with or without a physical GPU.
#
# `hardware.facter` already loads the virtio drivers (disk, net, GPU, RNG, balloon) and
# enables the VirtualBox, Hyper-V and Parallels guest support. This adds the rest.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  virt = config.hardware.facter.report.virtualisation or "none";
  isVm = virt != "none";
  desktop = config.fleet.desktop.enable;
  isQemu = builtins.elem virt [
    "qemu"
    "kvm"
    "bochs"
  ];
in
{
  config = lib.mkMerge [
    # Plasma needs a GL stack even when there is no physical GPU (virtio-gpu, llvmpipe).
    { hardware.graphics.enable = lib.mkIf desktop (lib.mkDefault true); }

    (lib.mkIf isVm {
      # Nothing to update in a VM's firmware, and no disk SMART data to watch.
      services.fwupd.enable = false;
    })

    # A VM without a desktop is watched on its serial console: the one a cloud provider shows.
    # It comes last, so a disk passphrase is asked for there too.
    (lib.mkIf (isVm && !desktop) {
      boot.kernelParams = [
        "console=tty0"
        "console=${if pkgs.stdenv.hostPlatform.isAarch64 then "ttyAMA0" else "ttyS0"},115200"
      ];
    })

    (lib.mkIf (isVm && desktop) {

      # How this VM draws: "virgl" (3D virtual GPU) or "software" (none), in
      # /run/fleet/graphics. Chrome picks its flags from it (apps.nix).
      systemd.tmpfiles.rules = lib.mkIf (config.fleet.graphics.virtual3d != null) [
        "f+ /run/fleet/graphics 0644 root root - ${
          if config.fleet.graphics.virtual3d then "virgl" else "software"
        }"
      ];
      systemd.services.fleet-graphics-detect = lib.mkIf (config.fleet.graphics.virtual3d == null) {
        description = "Detect whether this VM has a 3D virtual GPU";
        wantedBy = [
          "multi-user.target"
          "display-manager.service"
        ];
        before = [ "display-manager.service" ];
        after = [ "systemd-journald.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [
          config.systemd.package
          pkgs.gnugrep
          pkgs.coreutils
        ];
        # virtio-gpu logs its features when it starts: "features: +virgl" means 3D.
        script = ''
          mkdir -p /run/fleet
          if timeout 10 journalctl -k -b -o cat --no-pager | grep -q 'features: +virgl'; then
            echo virgl > /run/fleet/graphics
          else
            echo software > /run/fleet/graphics
          fi
        '';
      };
    })

    # QEMU / KVM / libvirt / Proxmox
    (lib.mkIf isQemu {
      services.qemuGuest.enable = true; # clean shutdown, snapshots and IP reporting from the host
      services.spice-vdagentd.enable = desktop; # shared clipboard and window auto-resize (SPICE)
    })

    (lib.mkIf (virt == "vmware") {
      virtualisation.vmware.guest.enable = true;
    })

    (lib.mkIf (virt == "xen") {
      services.xe-guest-utilities.enable = true;
    })
  ];
}
