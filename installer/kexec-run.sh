#!/bin/sh
# Switches the system this runs on, whatever Linux it is, to fleet's maintenance mode, without a
# restart: kexec loads its kernel over the running one. lib/fleet/switch.nix unpacks it here, with
# the machine's identity in ./carry, and starts it. Needs nothing from the system but a shell and
# coreutils. (After kexec-run.sh of github.com/nix-community/nixos-images, MIT.)
set -eu
dir=$(cd "$(dirname "$0")" && pwd)
cd "$dir"

# The machine's keys pass through this folder, on its old disk. Once the kernel has them, or cannot
# take them, they are overwritten.
forget() {
  find carry extra initrd -type f -exec shred -u {} + 2>/dev/null || true
  rm -rf carry extra initrd
}
trap forget EXIT

# What it takes along, as one more initrd: the identity, who may log in, and the network it has now.
rm -rf extra && mkdir -p extra/fleet-carry/ssh
chmod 700 extra extra/fleet-carry
cp -R carry/. extra/fleet-carry/
for home in /root ~; do
  for f in authorized_keys authorized_keys2; do
    [ -f "$home/.ssh/$f" ] || continue
    # Keys that let their owner in without conditions, as here they do. And a cloud image's root has
    # its key behind a command that refuses the login ("Please login as the user ..."): that one too.
    { grep -E '^(ssh|ecdsa|sk)-' "$home/.ssh/$f"
      grep -v '^[[:space:]]*#' "$home/.ssh/$f" | grep 'Please login as' | grep -oE '(ssh|ecdsa|sk)-[^ ]+ [A-Za-z0-9+/=]+.*'
    } >>extra/fleet-carry/ssh/authorized_keys || true
  done
done
[ ! -f /etc/ssh/authorized_keys.d/root ] || cat /etc/ssh/authorized_keys.d/root >>extra/fleet-carry/ssh/authorized_keys
./fleet-maintenance save-network extra/network
./fleet-maintenance pack extra >>initrd

load() { ./kexec --load bzImage --initrd=initrd --no-checks --command-line "$(cat cmdline)" "$@"; }
# The newer system call where the kernel has it (Secure Boot's lockdown wants it), else the older.
load --kexec-syscall-auto || load --kexec-syscall || {
  echo "kexec could not load the kernel:" >&2
  dmesg | tail -n 30 >&2 || true
  exit 1
}

# In the background, so that this connection can end properly first.
echo "switching to maintenance mode in 3 seconds"
nohup sh -c "sleep 3; cd /; '$dir/kexec' -e" >/dev/null 2>&1 &
