# fleet-image-identity <rt> <host> <out>: the fleet installer image (installer/image.nix)
# with one machine's identity put in, written to <out>. The identity is a second initrd in
# the same layout the kexec switch carries (installer/default.nix), so the installer comes up
# as <host>: on its tailnet name and on its Tailcat address. Never stored in the Nix store.
{
  writeShellApplication,
  coreutils,
  findutils,
  cpio,
  gzip,
  mtools,
  installerImage,
}:
writeShellApplication {
  name = "fleet-image-identity";
  runtimeInputs = [
    coreutils
    findutils
    cpio
    gzip
    mtools
  ];
  text = ''
    rt=$1 host=$2 out=$3
    ird=$rt/initrd
    mkdir -p "$ird/ssh" "$ird/fleet-carry/tailcat"
    install -m 600 "$rt/id/ssh_host_ed25519_key" "$ird/ssh/"
    install -m 644 "$rt/id/ssh_host_ed25519_key.pub" "$ird/ssh/"
    cp "$rt/id/provision_key.pub" "$ird/ssh/authorized_keys"
    echo "$host" > "$ird/fleet-carry/hostname"
    [ ! -s "$rt/id/tailscale-auth-key" ] || install -m 400 "$rt/id/tailscale-auth-key" "$ird/fleet-carry/"
    if [ -s "$rt/address" ]; then
      cp "$rt/id/tailcat/server.private.json" "$rt/id/tailcat/allow" "$rt/id/tailcat/authorized_keys" "$ird/fleet-carry/tailcat/"
    fi
    # No carried network: the installer uses DHCP. (Its restore step expects these files.)
    for f in addrs routes-v4 routes-v6; do echo '[]' > "$ird/$f.json"; done
    (cd "$ird" && find . | cpio -o -H newc --quiet | gzip -9) > "$rt/identity.img"

    install -m 600 ${installerImage}/fleet-installer.img "$rt/stick.img"
    MTOOLS_SKIP_CHECK=1 mcopy -o -i "$rt/stick.img@@1M" "$rt/identity.img" ::/identity.img
    install -m 600 "$rt/stick.img" "$out"
  '';
}
