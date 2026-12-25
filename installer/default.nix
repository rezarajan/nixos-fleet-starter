# The fleet's kexec installer: nixos-images' kexec installer, plus the machine's identity
# carried across kexec so it stays reachable the same way it was before.
#
# Before kexec, `fleet install` puts what the machine needs into /root/.fleet-carry:
#
#   hostname               the name the machine has on the tailnet now
#   tailscaled.state       its Tailscale node state, if it has one: the installer comes back
#                          as the SAME tailnet node (same name, same IP)
#   ssh_host_ed25519_key   the machine's identity from the fleet repo: decrypts the fleet
#   (+ .pub)               auth key, so Tailscale can rejoin if the state is missing or rejected
#   tailscale-auth-key     the key issued for this machine, or its own (lib/fleet/authkey.nix)
#   tailcat/               one-time Tailcat key, allow list: the SAME Tailcat address as before
#
# The upstream kexec script already carries SSH host keys, authorized_keys and the network
# config. We add the directory above to that same initrd, so nothing secret is ever in this
# image or in a Nix store: the image itself only embeds the *encrypted* secrets file.
{
  config,
  lib,
  pkgs,
  secretsFile,
  kexecRunSrc,
  usesTailscale,
  storedAuthKey,
  ...
}:
let
  carry = "/var/lib/fleet-carry";
  authKey = "/run/fleet-tailscale/auth-key";
in
{
  # Joins the fleet's Wi-Fi networks, if site.json declares any.
  imports = [ ./wifi.nix ];

  system.kexec-installer.name = "fleet-kexec-installer";

  # Upstream's kexec-run, with one addition: pack /root/.fleet-carry into the extra initrd.
  system.build.kexecRun = lib.mkForce (
    pkgs.runCommand "kexec-run" { } ''
      install -D -m 0755 ${kexecRunSrc} $out
      substituteInPlace $out --replace-fail \
        'find . | cpio -o -H newc' \
        'if test -d /root/.fleet-carry; then
        cp -a /root/.fleet-carry fleet-carry
        # Upstream restores ssh/ssh_host_* unconditionally and fails the boot when the old
        # system had no host keys (no OpenSSH). The machine identity key is the right one anyway.
        for k in /root/.fleet-carry/ssh_host_*; do test -e "$k" && cp -a "$k" ssh/; done
      fi
      find . | cpio -o -H newc'
      sed -i \
        -e 's|@init@|${config.system.build.toplevel}/init|' \
        -e 's|@kernelParams@|${lib.escapeShellArgs config.boot.kernelParams}|' \
        $out
      ${pkgs.shellcheck}/bin/shellcheck $out
    ''
  );

  # In the installer's initrd, after upstream restored its own files: unpack ours.
  boot.initrd.systemd.services.restore-fleet-carry = {
    unitConfig = {
      DefaultDependencies = false;
      RequiresMountsFor = "/sysroot";
      ConditionPathExists = "/fleet-carry";
    };
    wantedBy = [ "initrd.target" ];
    requiredBy = [ "rw-etc.service" ];
    after = [ "restore-state-from-initrd.service" ];
    before = [ "rw-etc.service" ];
    serviceConfig.Type = "oneshot";
    script = ''
      mkdir -m 700 -p /sysroot${carry}
      cp -a /fleet-carry/. /sysroot${carry}/
      if [ -f /fleet-carry/tailscaled.state ]; then
        mkdir -m 700 -p /sysroot/var/lib/tailscale
        install -m 600 /fleet-carry/tailscaled.state /sysroot/var/lib/tailscale/tailscaled.state
      fi
      if [ -f /fleet-carry/ssh_host_ed25519_key ]; then
        mkdir -m 755 -p /sysroot/etc/ssh
        install -m 400 /fleet-carry/ssh_host_ed25519_key /sysroot/etc/ssh/ssh_host_ed25519_key
        install -m 444 /fleet-carry/ssh_host_ed25519_key.pub /sysroot/etc/ssh/ssh_host_ed25519_key.pub
      fi
    '';
  };

  # Keep the tailnet name the machine had, or Tailscale would rename the node to "nixos"
  # and the connection `fleet` is using would no longer resolve.
  systemd.services.fleet-carry-hostname = {
    description = "Take the hostname carried over from before kexec";
    wantedBy = [ "multi-user.target" ];
    before = [ "tailscaled.service" ];
    requiredBy = [ "tailscaled.service" ];
    unitConfig.ConditionPathExists = "${carry}/hostname";
    serviceConfig.Type = "oneshot";
    script = ''${pkgs.nettools}/bin/hostname "$(cat ${carry}/hostname)"'';
  };

  # The static `ip` in the tarball, without the Python its routel script would need. That is in no
  # binary cache: it would be built each time, and on emulated ARM it does not build.
  nixpkgs.overlays = [
    (_: prev: {
      iproute2 =
        if prev.stdenv.hostPlatform.isStatic then
          prev.iproute2.override { python3 = null; }
        else
          prev.iproute2;
    })
  ];

  # ── Tailscale: same node if its state was carried, else join with its key ──
  sops = {
    defaultSopsFile = secretsFile;
    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
    secrets = lib.mkIf (usesTailscale && storedAuthKey) { tailscale-auth-key = { }; };
  };
  services.tailscale = lib.mkIf usesTailscale {
    enable = true;
    authKeyFile = authKey;
    extraUpFlags = [ "--ssh" ];
    extraSetFlags = [ "--ssh" ];
    openFirewall = true;
  };

  # The machine's key, if one was carried over; else the fleet's, if one is stored.
  systemd.services.tailscaled-autoconnect = lib.mkIf usesTailscale {
    preStart = ''
      install -d -m 700 ${dirOf authKey}
      take() { if [ -s "$1" ]; then install -m 400 "$1" ${authKey}; exit 0; fi; }
      take ${carry}/tailscale-auth-key
      ${lib.optionalString storedAuthKey "take ${config.sops.secrets.tailscale-auth-key.path}"}
      echo "no Tailscale auth key: this machine stays off the tailnet unless its state was carried over"
      touch ${authKey}
    '';
  };

  # ── Tailcat: the same one-time address the machine had before kexec ──────────
  # Forwards to the installer's sshd, which still requires the provisioning key.
  systemd.services.fleet-tailcat-provision = {
    description = "One-time Tailcat access for provisioning";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
      "sshd.service"
    ];
    unitConfig.ConditionPathExists = "${carry}/tailcat/server.private.json";
    serviceConfig = {
      ExecStart = pkgs.writeShellScript "fleet-tailcat-provision" ''
        exec ${lib.getExe pkgs.tailcat} serve \
          --key=${carry}/tailcat/server.private.json \
          --allow="$(tr '\n' ',' < ${carry}/tailcat/allow | sed 's/,$//')" \
          22
      '';
      Restart = "always";
      RestartSec = 5;
    };
  };

  environment.systemPackages = [
    pkgs.tailcat
    pkgs.jq
    pkgs.nixos-facter
  ];

  # `fleet` checks for this to know it is talking to the fleet installer.
  environment.etc."fleet-installer".text = "1\n";

  # The same installer for `fleet image`: kernel, initrd and kernel command line, which a
  # boot loader on a USB stick loads, with the machine's identity as a second initrd.
  system.build.fleetBoot = pkgs.runCommand "fleet-installer-boot" { } ''
    mkdir $out
    ln -s ${config.system.build.kernel}/${config.system.boot.loader.kernelFile} $out/bzImage
    ln -s ${config.system.build.netbootRamdisk}/initrd $out/initrd
    echo "init=${config.system.build.toplevel}/init ${toString config.boot.kernelParams}" > $out/cmdline
  '';
}
