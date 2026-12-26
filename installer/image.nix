# Maintenance mode as a disk image, for a USB stick or a virtual machine: one FAT32 partition that
# Limine boots on UEFI (EFI/BOOT/BOOTX64.EFI, or BOOTAA64.EFI for ARM) and, for x86, on legacy
# BIOS (stage 1 in the MBR, limine-bios.sys on the partition). It loads the kernel, the layers
# (default.nix) and /identity.img: who the machine is. Here that one is empty; `fleet image` puts
# it in when it writes the file, so no machine's keys are ever in the Nix store.
{
  runCommand,
  util-linux,
  dosfstools,
  mtools,
  limine,
  cpio,
  gzip,
  boot,
  # The machines' package set, which may be of another architecture than the one this is built
  # on: only its boot loader file is copied, nothing of it runs.
  targetPkgs,
}:
let
  x86 = targetPkgs.stdenv.hostPlatform.isx86_64;
  efi = if x86 then "BOOTX64.EFI" else "BOOTAA64.EFI";
in
runCommand "fleet-installer-image"
  {
    nativeBuildInputs = [
      util-linux
      dosfstools
      mtools
      limine
      cpio
      gzip
    ];
  }
  ''
    boot=${boot}
    # What it holds, plus 40 MB for the identity, the boot loader and the file system itself.
    size=$(( $(cat $boot/bzImage $boot/*.img | wc -c) / 1048576 + 40 ))
    img=fleet-installer.img
    truncate -s "''${size}M" $img
    printf 'label: dos\nstart=2048, type=c, bootable\n' | sfdisk --quiet $img
    # FLEETBOOT: how maintenance mode finds the image it came from (agent/identity.go).
    mkfs.vfat -F 32 -n FLEETBOOT --offset 2048 $img $(( size * 1024 - 1024 )) >/dev/null
    p="$img@@1M"

    entry() {
      cat <<CONF

    /$1
        protocol: linux
        path: boot():/bzImage
    $(sed 's|^|    module_path: boot():/|' $boot/layers)
        module_path: boot():/identity.img
        cmdline: $(cat $boot/cmdline)$2
    CONF
    }
    {
      echo "timeout: 3"
      entry "Maintenance mode" ""
      entry "Maintenance mode, with a root shell on the second screen (Alt+F2)" " fleet.shell"
      # An image installs a machine once (agent/identity.go); this one does it over.
      entry "Install again, although this image has installed this machine" " fleet.again"
    } > limine.conf

    # An empty identity: boots, but joins nothing. `fleet image` replaces it.
    mkdir empty && (cd empty && find . | cpio -o -H newc --quiet | gzip -9) > identity.img

    export MTOOLS_SKIP_CHECK=1
    mmd -i $p ::/EFI ::/EFI/BOOT
    mcopy -i $p $boot/bzImage ::/bzImage
    while read -r l; do mcopy -i $p $boot/$l ::/$l; done < $boot/layers
    mcopy -i $p $boot/schematic.json ::/schematic.json
    mcopy -i $p identity.img ::/identity.img
    mcopy -i $p limine.conf ::/limine.conf
    mcopy -i $p ${targetPkgs.limine}/share/limine/${efi} ::/EFI/BOOT/${efi}
    ${
      if x86 then
        "mcopy -i $p ${limine}/share/limine/limine-bios.sys ::/limine-bios.sys; limine bios-install $img >/dev/null"
      else
        ""
    }

    mkdir $out && mv $img $out/
  ''
