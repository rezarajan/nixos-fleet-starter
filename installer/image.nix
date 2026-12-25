# The fleet installer as a USB stick image: one FAT32 partition that Limine boots on UEFI
# (EFI/BOOT/BOOTX64.EFI, or BOOTAA64.EFI for ARM) and, for x86, on legacy BIOS (stage 1 in the
# MBR, limine-bios.sys on the partition). It loads the installer's kernel and initrd, plus
# /identity.img: a second initrd with one machine's identity. Here it is empty; `fleet image
# <host>` puts the machine's in, at write time, so no machine's keys are ever in the Nix store.
{
  runCommand,
  util-linux,
  dosfstools,
  mtools,
  limine,
  cpio,
  gzip,
  installerBoot,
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
    boot=${installerBoot}
    # Kernel + initrd, plus 64 MB for the identity and the boot loader.
    size=$(( ($(stat -L -c %s $boot/bzImage) + $(stat -L -c %s $boot/initrd)) / 1048576 + 64 ))
    img=fleet-installer.img
    truncate -s "''${size}M" $img
    printf 'label: dos\nstart=2048, type=c, bootable\n' | sfdisk --quiet $img
    mkfs.vfat -F 32 -n FLEETBOOT --offset 2048 $img $(( size * 1024 - 1024 )) >/dev/null
    p="$img@@1M"

    cat > limine.conf <<CONF
    timeout: 3

    /Fleet installer
        protocol: linux
        path: boot():/bzImage
        module_path: boot():/initrd
        module_path: boot():/identity.img
        cmdline: $(cat $boot/cmdline)
    CONF

    # An empty identity: boots, but joins nothing. `fleet image` replaces it.
    mkdir empty && (cd empty && find . | cpio -o -H newc --quiet | gzip -9) > identity.img

    export MTOOLS_SKIP_CHECK=1
    mmd -i $p ::/EFI ::/EFI/BOOT
    mcopy -i $p $boot/bzImage ::/bzImage
    mcopy -i $p $boot/initrd ::/initrd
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
