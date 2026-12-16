# The machines in this fleet: one entry per machine, named as its hostname (and tailnet
# name). Each value is a NixOS module with that machine's own settings; `{ }` means "the
# fleet defaults". `fleet install <name>` does the rest: it records the machine's hardware
# in hosts/<name>/facter.json, picks the disk from it, and installs.
#
# Useful per-machine settings:
#   machine.disk.device = "/dev/disk/by-id/...";  # only if it has several equal-size disks
#   machine.disk.encrypt = false;                  # nobody can type a passphrase at boot (VMs)
#   machine.boot.loader = "systemd-boot";          # default: limine
#   access.ssh.enable = true;                      # any access.* setting from site.nix
{
  example-pc = { };
}
