# fleet-image-identity <rt> <flake> <host> <wifi> <out> [disk|pxe]: the image of a schematic
# (installer/default.nix) with one machine's identity put in (carry.nix), written to <out>. With
# <host> "", any machine's: it then names itself. The identity is never stored in the Nix store.
#
#   disk   a file, for a USB stick or a virtual machine (installer/image.nix)
#   pxe    a folder, for a network boot with iPXE
{
  writeShellApplication,
  coreutils,
  findutils,
  cpio,
  gzip,
  mtools,
  fleet-carry,
  installerImage,
  installerPxe,
}:
writeShellApplication {
  name = "fleet-image-identity";
  runtimeInputs = [
    coreutils
    findutils
    cpio
    gzip
    mtools
    fleet-carry
  ];
  text = ''
    rt=$1 flake=$2 host=$3 wifi=$4 out=$5 format=''${6:-disk}
    case $format in disk | pxe) ;; *) echo "fleet: --format is disk or pxe" >&2; exit 2 ;; esac
    umask 077
    mkdir -p "$rt/initrd"
    fleet-carry "$rt" "$flake" "$host" "$wifi" "$rt/initrd/fleet-carry"
    # Its own number: it installs a machine once (installer/agent/identity.go).
    od -An -tx1 -N16 /dev/urandom | tr -d ' \n' >"$rt/initrd/fleet-carry/image-id"
    # For any machine: a secret, for each to stay one tailnet device however often it starts (the same).
    [ -n "$host" ] || od -An -tx1 -N32 /dev/urandom | tr -d ' \n' >"$rt/initrd/fleet-carry/machine-seed"
    (cd "$rt/initrd" && find . | cpio -o -H newc --quiet -R 0:0 | gzip -9) >"$rt/identity.img"

    if [ "$format" = pxe ]; then
      mkdir -p "$out"
      install -m 644 ${installerPxe}/{bzImage,initrd,boot.ipxe} "$out/"
      install -m 600 "$rt/identity.img" "$out/identity.img"
      exit 0
    fi

    # Written beside its place first (large, and maybe on another disk than $rt, which is in memory).
    trap 'rm -f "$out.part"' EXIT
    install -m 600 ${installerImage}/fleet-installer.img "$out.part"
    MTOOLS_SKIP_CHECK=1 mcopy -o -i "$out.part@@1M" "$rt/identity.img" ::/identity.img
    mv "$out.part" "$out"
  '';
}
