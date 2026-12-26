# ARM, built and booted: `nix build .#arm-test`, on an ARM computer, or one that can build for ARM
# (docs/how-to/run-servers-and-cloud-machines.md). Builds what `fleet install` puts on an ARM
# machine, and boots the image it writes in an emulated one, through UEFI and Limine, until maintenance
# mode is up under the machine's name. No KVM needed, so it is slow: some minutes.
{
  pkgs, # this computer's, for the emulator
  arm, # ARM's, for the emulated machine's firmware
  fleet, # tests/servers, whose edge-1 is an ARM machine
}:
let
  packages = fleet.packages.aarch64-linux;
  # What `fleet image` writes a stick with, for an ARM machine.
  inherit (fleet.legacyPackages.${pkgs.stdenv.hostPlatform.system}.fleet.stepsFor.aarch64-linux)
    fleet-image-identity
    ;
in
pkgs.runCommand "arm-test"
  {
    nativeBuildInputs = [
      pkgs.qemu
      pkgs.openssh
      fleet-image-identity
    ];
    # Built, not only evaluated: its kernel, boot loader and services.
    machine = packages.edge-1;
    kexec = "${packages.installer}/fleet-maintenance-aarch64-linux.tar.gz";
  }
  ''
    test -s "$kexec" && test -x "$machine/bin/switch-to-configuration" || { echo "not all of it was built" >&2; exit 1; }
    mkdir -p rt/id
    ssh-keygen -q -t ed25519 -N "" -C "" -f rt/id/ssh_host_ed25519_key
    ssh-keygen -q -t ed25519 -N "" -C "" -f rt/id/provision_key
    fleet-image-identity "$PWD/rt" "$PWD" edge-1 '{}' stick.img
    qemu-system-aarch64 -M virt -cpu cortex-a72 -accel tcg,thread=multi -smp 4 -m 4096 \
      -drive if=pflash,format=raw,readonly=on,file=${arm.OVMF.firmware} \
      -device qemu-xhci -drive if=none,id=stick,format=raw,file=stick.img -device usb-storage,drive=stick \
      -nic none -display none -monitor none -serial file:console.log &
    qemu=$!
    for _ in $(seq 240); do
      if grep -aq "edge-1: MAINTENANCE MODE" console.log 2>/dev/null; then echo "the ARM installer booted"; kill $qemu; touch $out; exit 0; fi
      kill -0 $qemu 2>/dev/null || break
      sleep 5
    done
    echo "the ARM installer did not boot:" >&2
    tail -n 60 console.log >&2 || true
    exit 1
  ''
