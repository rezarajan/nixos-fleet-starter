# Maintenance mode's own services, on top of the bare system (base.nix): the machine takes the
# identity it was given, gets onto the network, the tailnet and Tailcat, shows what it is and what
# it is doing, and installs its own system when `fleet install` hands it a plan (agent/).
#
# Who the machine is comes in a last initrd, made when an image is written (lib/fleet/image.nix)
# or when a running system switches to maintenance mode (kexec-run.sh), and agent/init.go puts
# it in /var/lib/fleet-carry. Nothing secret is in this image or in a Nix store:
#
#   hostname             the machine it is for (an image for any machine has none), or, after a
#                        switch, the name the machine has on the tailnet now
#   image-id             an image's own number, so that it installs a machine once (agent/identity.go)
#   machine-seed         a secret, so that a machine is one tailnet device each time it starts
#   tailscaled.state     its Tailscale node state, if it has one: it comes back as the SAME tailnet
#                        device (same name, same IP)
#   tailscale-auth-key   what it joins the tailnet with otherwise
#   tailcat/             its one-time Tailcat key, who may connect, and the address
#   wifi/                the fleet's Wi-Fi networks, for iwd (extensions/wifi.nix)
#   ssh/                 the machine's host key, and who may log in
{
  config,
  lib,
  pkgs,
  ...
}:
let
  carry = "/var/lib/fleet-carry";
  agent = pkgs.buildGoModule {
    pname = "fleet-maintenance";
    version = "1";
    src = ./agent;
    vendorHash = null; # the standard library only
    env.CGO_ENABLED = 0;
    ldflags = [
      "-s"
      "-w"
    ];
    nativeCheckInputs = [ pkgs.cpio ];
    meta.mainProgram = "fleet-maintenance";
  };
  run = lib.getExe agent;
  tools = [ "/run/current-system/sw" ];
in
{
  imports = [ ./base.nix ];

  system.build.fleetAgent = agent;
  environment.systemPackages = [
    agent
    pkgs.tailcat
  ];

  # `fleet` checks for this to know what it is talking to.
  environment.etc."fleet-installer".text = "2\n";

  systemd.services.fleet-identity = {
    description = "The machine's name, and whether this image has installed it already";
    wantedBy = [ "multi-user.target" ];
    before = [
      "network-pre.target"
      "tailscaled.service"
      "sshd.service"
    ];
    wants = [ "network-pre.target" ];
    path = tools;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${run} identity";
    };
  };

  # Its image is still first in the boot order: once the screen was read, its own disk is next.
  systemd.services.fleet-start-disk = {
    description = "Restart into the installed system";
    wantedBy = [ "multi-user.target" ];
    after = [ "fleet-identity.service" ];
    unitConfig.ConditionPathExists = "/run/fleet-install/start-disk";
    serviceConfig.ExecStart = [
      "${lib.getExe' pkgs.coreutils "sleep"} 10"
      "${config.systemd.package}/bin/systemctl reboot"
    ];
    serviceConfig.Type = "oneshot";
  };

  # ── SSH: only with the keys carried along ────────────────────────────────────
  services.openssh = {
    hostKeys = lib.mkForce [
      {
        type = "ed25519";
        path = "${carry}/ssh/ssh_host_ed25519_key"; # made up at boot if none came along
      }
    ];
    authorizedKeysFiles = lib.mkForce [ "${carry}/ssh/authorized_keys" ];
  };

  # ── Tailscale: the same device if its state came along, else a new one with its key ──
  services.tailscale = {
    enable = true;
    authKeyFile = "${carry}/tailscale-auth-key";
    extraUpFlags = [ "--ssh" ];
    extraSetFlags = [ "--ssh" ];
  };
  systemd.services.tailscaled.unitConfig.ConditionPathExists = [
    "|${carry}/tailscaled.state"
    "|${carry}/tailscale-auth-key"
    # Installed already: the tailnet device is the installed system's, and there must be no other.
    "!/run/fleet-install/spent"
  ];
  # The network may take its time, and nobody is there to try again.
  systemd.services.tailscaled-autoconnect = {
    unitConfig.ConditionPathExists = [
      "${carry}/tailscale-auth-key"
      "!/run/fleet-install/spent"
    ];
    unitConfig.StartLimitIntervalSec = 0;
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = 10;
      TimeoutStartSec = 180;
    };
  };
  systemd.services.tailscaled-set.unitConfig.ConditionPathExists = [
    "|${carry}/tailscaled.state"
    "|${carry}/tailscale-auth-key"
    "!/run/fleet-install/spent"
  ];

  # ── Tailcat: the same one-time address in every stage ────────────────────────
  # Forwards to sshd, which still requires the provisioning key.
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

  # ── The install, on the machine itself (agent/install.go) ────────────────────
  systemd.services.fleet-install = {
    description = "Install this machine's own system";
    path = tools;
    environment.HOME = "/root";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${run} run";
    };
  };

  # ── What a person at the machine sees ────────────────────────────────────────
  systemd.services.fleet-dashboard = {
    description = "Dashboard";
    wantedBy = [ "multi-user.target" ];
    after = [ "fleet-identity.service" ];
    path = tools;
    environment.TERM = "linux";
    serviceConfig = {
      ExecStart = "${run} dashboard";
      Restart = "always";
      RestartSec = 1;
      TTYPath = "/dev/tty1";
      TTYReset = true;
      TTYVHangup = true;
      StandardInput = "tty-force";
      StandardOutput = "tty";
      StandardError = "journal";
    };
  };
  systemd.services.fleet-console = {
    description = "Dashboard, as lines on the serial ports";
    wantedBy = [ "multi-user.target" ];
    after = [ "fleet-identity.service" ];
    path = tools;
    serviceConfig = {
      ExecStart = "${run} console";
      Restart = "always";
      RestartSec = 1;
    };
  };
  # No login prompt anywhere: there is nothing to do here that `fleet` does not do. The boot menu
  # has an entry with a root shell on the second screen (Alt+F2), for a network that needs a hand.
  systemd.services."getty@".enable = false;
  systemd.services."autovt@".enable = false;
  systemd.services."serial-getty@".enable = false;
  systemd.services.fleet-shell = {
    description = "A root shell on tty2";
    wantedBy = [ "multi-user.target" ];
    unitConfig.ConditionKernelCommandLine = "fleet.shell";
    environment.TERM = "linux";
    serviceConfig = {
      ExecStart = "${pkgs.bashInteractive}/bin/bash --login";
      WorkingDirectory = "/";
      Restart = "always";
      TTYPath = "/dev/tty2";
      TTYReset = true;
      StandardInput = "tty-force";
      StandardOutput = "tty";
      StandardError = "tty";
    };
  };
}
