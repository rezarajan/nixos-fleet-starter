# How to run servers and cloud machines

*How-to: machines without a desktop, on-prem or at a cloud provider, on a tailnet or not.*

A server is a [sealed machine](run-a-sealed-fleet.md) with the desktop off. Everything else
(install, deploy, secrets) works as for any machine.

## Say once what a server is

Machines alike share their settings through a tag. With `fleet set`: the machine, `tags`, add
`server`; from then on the tag is in the list of targets, and you set its settings as you would a
machine's. It ends up in `site.json`:

```json
"tagged": {
  "server": {
    "sealed": true,
    "desktop": { "enable": false },
    "disk": { "encrypt": false }
  }
}
```

and in each server's `host.json`:

```json
{ "tags": ["server"] }
```

`site.json`'s own settings come first, then the tag's, then the machine's: the later one wins.
If two tags of one machine disagree on a setting, the build stops and names both; set it in the
machine's `host.json`. A tag also names a group: `fleet deploy @server`, `fleet status @server`,
`colmena exec --on @server`.

For NixOS settings (not `fleet.*`) by tag, use `shared/default.nix`:

```nix
{ config, lib, ... }:
{
  services.prometheus.exporters.node.enable = lib.elem "server" config.fleet.tags;
}
```

`"disk": { "encrypt": false }` is there because nobody is at a server's console to type a
passphrase at boot. Leave encryption on where a TPM can unlock the disk
([how](install-a-machine.md#physical-machines-with-disk-encryption)).

## A cloud machine

1. Create an instance with any common Linux and your SSH key for `root`. Load the key in
   your agent: `ssh-add <key>`. The installer runs from memory, so an instance with very little
   RAM cannot be installed this way.
2. Add it (`fleet add`, sealed), tag it, and install over its public address:
   ```bash
   fleet install web-1 --via ssh:root@203.0.113.10
   ```
   This erases the instance's disk. The first connection is plain SSH: `fleet` cannot know the
   host key of a system it did not install.
3. Commit what it recorded.

A virtual machine without a desktop also uses its serial console, which is the one a provider
shows in its web console.

The network is set up with DHCP. A provider that hands out addresses another way needs
`networking.*` settings in the machine's `configuration.nix` before you install it.

## ARM machines

ARM machines (`aarch64`) with UEFI install like any other: ARM cloud instances, servers, and
boards whose firmware provides UEFI. Say what it is before you install it, with `fleet set` or in
its `host.json`:

```json
{ "system": "aarch64-linux" }
```

`fleet install` compares this with the real machine before it changes anything. A board that
boots some other way (a Raspberry Pi with its stock firmware) cannot be installed by `fleet`: put
NixOS on it with its own image, then [`fleet adopt`](adopt-a-machine.md) it.

Your computer must be able to build for ARM. On an ARM computer that is a given. On an x86 one,
any of these will do, and `fleet` stops and says so if there is none:

- NixOS: `boot.binfmt.emulatedSystems = [ "aarch64-linux" ];`. Most packages are downloaded, not
  built. The first ARM install after an update does build the installer, and a few packages in it
  (ZFS is the largest), so give it time.
- Another Linux: `qemu-user-static`, and `extra-platforms = aarch64-linux` in `/etc/nix/nix.conf`.
- A remote builder that is ARM (`nix.buildMachines`).

It works the other way round too: from an ARM computer to x86 machines. An open machine builds
its own deploys; only its installation needs this.

## Without a tailnet

Turn Tailscale off and OpenSSH on, for the whole fleet in `site.json` or by tag:

```json
"access": {
  "tailscale": { "enable": false },
  "ssh": { "enable": true, "lan": true }
}
```

`lan` opens port 22 on every network the machine is on, the internet included: keys only, no
root. If the machine's name does not resolve from where you deploy, say where it is, in its
`host.json`:

```json
"access": { "address": "203.0.113.10" }
```

`fleet deploy` and `fleet status` then accept only the host key recorded in the machine's
`identity.json`, so nobody can stand in for it.

## Several disks, RAID, ZFS

The standard layout is one disk with btrfs. For anything else, set
`"disk": { "layout": "custom" }` and describe the disks in the machine's `configuration.nix`, as
[disko](https://github.com/nix-community/disko) does (`disko.devices`). `fleet install` erases
and partitions them all. What changes:

- You choose the file systems, `/boot` included. Limine and systemd-boot need a FAT `/boot`.
- `/boot` on a mirror needs the default loader, Limine, and
  `boot.loader.efi.canTouchEfiVariables = false`, so that either disk boots alone.
- There are no snapshots, and no scrub unless you turn one on.
- With `disk.encrypt` on, `fleet install` asks for the passphrase and leaves it in
  `/tmp/luks-passphrase` for your layout to use (`passwordFile`).

A mirrored pair, written out: [`tests/servers`](../../tests/servers/hosts/managed/db-1/configuration.nix).

## A secret for one machine

`secrets/common.yaml` can be read by every machine. A database password should not be:

Say in its `configuration.nix` that it needs one:

```nix
{ hostSecretsFile, ... }:
{
  sops.secrets.db-password = {
    sopsFile = hostSecretsFile;
    owner = "postgres";
  };
}
```

`fleet secret` then lists `db-1:db-password`, missing: choose it and type the value (or
`set-secret --host db-1 value db-password`). It goes in `secrets/hosts/db-1.yaml`, which only db-1
and the admins can decrypt, and the service reads it from `/run/secrets/db-password`. If you store a secret before the machine
is installed, `fleet install` gives the machine access to it.
