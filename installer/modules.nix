# The drivers in maintenance mode: what disks, wired network cards, keyboards and screens need, on
# PCs, servers, virtual machines and ARM boards, with everything those drivers use in turn. The
# rest (sound, cameras, Fibre Channel cards, ...) is left out; the `drivers` extension has it all.
{
  lib,
  runCommand,
  binutils,
  kmod,
  kernel,
  aarch64,
}:
let
  keep = [
    # Disks and what is on them
    "drivers/ata"
    "drivers/block"
    "drivers/nvme"
    "drivers/scsi"
    "drivers/message"
    "drivers/md"
    "drivers/mmc"
    "drivers/ufs"
    "drivers/nvdimm"
    "drivers/pci"
    "fs/btrfs"
    "fs/ext4"
    "fs/xfs"
    "fs/f2fs"
    "fs/fat"
    "fs/exfat"
    "fs/nls"
    "fs/isofs"
    "fs/fuse"
    "fs/overlayfs"
    "fs/squashfs"
    "fs/erofs"
    "fs/efivarfs"
    "fs/configfs"
    "fs/autofs"
    "fs/9p"
    "crypto"
    "arch"
    "lib"
    # Network
    "drivers/net"
    "net/core"
    "net/ipv4"
    "net/ipv6"
    "net/netfilter"
    "net/packet"
    "net/unix"
    "net/netlink"
    "net/8021q"
    "net/bridge"
    "net/tls"
    "net/vmw_vsock"
    # Keyboards, screens, consoles
    "drivers/usb/host"
    "drivers/usb/storage"
    "drivers/usb/core"
    "drivers/usb/common"
    "drivers/usb/typec"
    "drivers/usb/dwc3"
    "drivers/usb/chipidea"
    "drivers/usb/musb"
    "drivers/hid/(hid|hid-generic|hid-apple|hid-hyperv|hid-lenovo|hid-logitech.*|hid-microsoft|hid-cherry|hid-multitouch|hid-roccat|hid-corsair|usbhid|i2c-hid|surface-hid|amd-sfh-hid|intel-ish-hid)"
    "drivers/input/keyboard"
    "drivers/input/serio"
    "drivers/input/mouse"
    "drivers/input/misc"
    "drivers/gpu/drm/ast"
    "drivers/gpu/drm/bochs"
    "drivers/gpu/drm/hyperv"
    "drivers/gpu/drm/mgag200"
    "drivers/gpu/drm/qxl"
    "drivers/gpu/drm/sysfb"
    "drivers/gpu/drm/tiny"
    "drivers/gpu/drm/virtio"
    "drivers/gpu/drm/vmwgfx"
    "drivers/tty"
    "drivers/char/ipmi"
    "drivers/char/hw_random"
    "drivers/char/virtio_console.ko"
    # Virtual machines
    "drivers/virtio"
    "drivers/hv"
    "drivers/xen"
    "drivers/firmware"
    # What a laptop's keyboard, or a card behind Thunderbolt, hangs on
    "drivers/thunderbolt"
    "drivers/i2c/busses"
    "drivers/pinctrl"
    "drivers/acpi"
    "drivers/watchdog"
  ]
  # On a board, clocks and voltages are drivers too, and nothing works without them.
  ++ lib.optionals aarch64 [
    "drivers/bus"
    "drivers/clk"
    "drivers/dma"
    "drivers/gpio"
    "drivers/interconnect"
    "drivers/iommu"
    "drivers/mailbox"
    "drivers/mfd"
    "drivers/nvmem"
    "drivers/phy"
    "drivers/pmdomain"
    "drivers/power/reset"
    "drivers/regulator"
    "drivers/reset"
    "drivers/rtc"
    "drivers/soc"
    "drivers/spi"
  ];
  # Out of those again: rare or very large hardware, and radios (extensions/wifi.nix).
  drop = [
    "arch/x86/kvm"
    "arch/arm64/kvm"
    "drivers/block/drbd"
    "drivers/mmc/host/.*test"
    "drivers/net/(wireless|wwan|wan|can|ieee802154|arcnet|fddi|netdevsim|dsa|plip|slip|hamradio|appletalk|ipa|ovpn|pse-pd)"
    "drivers/net/ethernet/(netronome|cavium|mellanox/mlxsw|sfc/siena|microchip/(sparx5|lan966x|vcap)|ti|mscc|pensando|fungible|brocade|wangxun/.*vf|meta)"
    "drivers/pci/(endpoint|switch)"
    "drivers/scsi/(aic94xx|bfa|be2iscsi|bnx2fc|bnx2i|csiostor|cxgbi|cxlflash|elx|fcoe|fnic|libfc|lpfc|mvsas|pcmcia|pm8001|qedf|qedi|qla2xxx|qla4xxx|snic|esas2r|libfcoe|iscsi_tcp|scsi_debug)"
    "drivers/tty/(serial/8250/.*test|ipwireless|n_gsm)"
    "drivers/xen/.*back"
    "fs/xfs/.*test"
    "lib/.*(test|kunit)"
    "drivers/hid/hid-roccat-.*"
    "crypto/(tcrypt|.*test)"
  ];
in
runCommand "fleet-installer-modules"
  {
    nativeBuildInputs = [
      kmod
      binutils
    ];
  }
  ''
    from=${lib.getOutput "modules" kernel}/lib/modules/*
    from=$(echo $from)
    to=$out/lib/modules/$(basename "$from")
    mkdir -p "$to"
    tmp=$PWD; cd "$from"
    find kernel -name '*.ko*' | sort > $tmp/all
    # The rule for a name: a folder with all that is in it, or one module.
    grep -E '^kernel/(${lib.concatStringsSep "|" keep})([/.]|$)' $tmp/all |
      grep -vE '^kernel/(${lib.concatStringsSep "|" drop})' > $tmp/want
    # With what they use: modules.dep has, for each, everything it needs.
    awk 'NR == FNR { want[$1] = 1; next }
      { m = $1; sub(":$", "", m); if (m in want) { print m; for (i = 2; i <= NF; i++) print $i } }' $tmp/want modules.dep | sort -u > $tmp/files
    # Unpacked: the store packs them again, all together, and much smaller.
    while read -r m; do
      mkdir -p "$to/$(dirname "$m")"
      case $m in
        *.xz) xz -dc "$m" > "$to/''${m%.xz}" ;;
        *) cp "$m" "$to/$m" ;;
      esac
    done < $tmp/files
    # Type information for tracing tools, a third of every file: nothing here traces.
    find "$to" -name '*.ko' -print0 | xargs -0 -P "$NIX_BUILD_CORES" -n 50 sh -c 'for m; do objcopy -R .BTF "$m"; done' sh
    sed 's/\.xz$//' modules.order > "$to/modules.order"
    cp modules.builtin modules.builtin.modinfo modules.cer "$to/"
    depmod -b $out -a "$(basename "$from")"
  ''
