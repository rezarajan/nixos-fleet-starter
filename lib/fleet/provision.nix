# fleet-provision <rt> <dir>: put the machine's Tailcat key, allow list and provisioning SSH
# key in <dir> on the machine, and start Tailcat there right away as a second way in (needs
# nix on the machine; skipped otherwise). The started server stops at the next kexec or
# activation, where fleet-tailcat-provision (modules/access.nix) takes over the same key.
{
  writeShellApplication,
  targetPkgs, # the machine's, which runs these: not those of the computer you type fleet on
  fleet-on,
}:
let
  inherit (targetPkgs) tailcat;
  login = targetPkgs.callPackage ../tailcat-login.nix { };
in
writeShellApplication {
  name = "fleet-provision";
  runtimeInputs = [ fleet-on ];
  text = ''
    rt=$1 dir=$2
    [ -s "$rt/address" ] || exit 0
    on() { fleet-on "$rt" root "$@"; }
    for f in server.private.json allow authorized_keys; do
      on "install -D -m 400 /dev/stdin '$dir/$f'" < "$rt/id/tailcat/$f"
    done
    if on 'command -v nix-store >/dev/null' 2>/dev/null \
      && PATH="$rt/conn/bin:$PATH" nix copy --no-check-sigs --to ssh-ng://root@fleet-target ${tailcat} ${login} 2>/dev/null; then
      # Already serving (an earlier run): the key is derived, so it is the same one.
      on "systemctl -q is-active fleet-tailcat-provision fleet-tailcat-provision-pre || systemd-run --quiet --collect --unit=fleet-tailcat-provision-pre -p Environment=HOME=/root \
        ${tailcat}/bin/tailcat serve --key=$dir/server.private.json --allow=\$(paste -sd, $dir/allow) \
        --ssh-authorized-keys=$dir/authorized_keys ssh -- ${login}" \
        && echo "    ✓ Tailcat running on the machine as a second way in" >&2
    fi
    exit 0
  '';
}
