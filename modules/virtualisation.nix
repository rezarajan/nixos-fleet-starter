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
  isQemu = builtins.elem virt [
    "qemu"
    "kvm"
    "bochs"
  ];
in
{
  options.machine.graphics.virtual3d = lib.mkOption {
    type = lib.types.nullOr lib.types.bool;
    default = null;
    description = ''
      Whether this VM has a 3D-capable virtual GPU (virtio-gpu with virgl: libvirt with 3D
      acceleration, or QEMU -device virtio-vga-gl). null (the default): detected at every
      boot, since it depends on how the host runs the VM, not on the VM itself. true/false:
      fixed. Physical machines use their GPU as is. Applications read the result from
      /run/fleet/graphics: "virgl" or "software" on VMs, absent on physical machines.
    '';
  };

  config = lib.mkMerge [
    # Plasma needs a GL stack even when there is no physical GPU (virtio-gpu, llvmpipe).
    { hardware.graphics.enable = lib.mkDefault true; }

    (lib.mkIf isVm {
      # Nothing to update in a VM's firmware, and no disk SMART data to watch.
      services.fwupd.enable = false;

      # How this VM draws: "virgl" (3D virtual GPU) or "software" (none), in
      # /run/fleet/graphics. Chrome picks its flags from it (apps.nix).
      systemd.tmpfiles.rules = lib.mkIf (config.machine.graphics.virtual3d != null) [
        "f+ /run/fleet/graphics 0644 root root - ${
          if config.machine.graphics.virtual3d then "virgl" else "software"
        }"
      ];
      systemd.services.fleet-graphics-detect = lib.mkIf (config.machine.graphics.virtual3d == null) {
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
      services.spice-vdagentd.enable = true; # shared clipboard and window auto-resize (SPICE)
    })

    (lib.mkIf (virt == "vmware") {
      virtualisation.vmware.guest.enable = true;
    })

    (lib.mkIf (virt == "xen") {
      services.xe-guest-utilities.enable = true;
    })
  ];
}
