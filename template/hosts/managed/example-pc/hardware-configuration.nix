# This machine's hardware: facter.json (from nixos-facter), recorded when it was installed.
# After a hardware change, record it again: `sudo fleet-hardware` on the machine, or
# `fleet hardware <name>` in the fleet repo. Add hardware settings of your own here.
{ lib, ... }:
{
  hardware.facter.reportPath = lib.mkIf (builtins.pathExists ./facter.json) ./facter.json;
}
