# The operating system of maintenance mode: what a machine runs, whole in memory, from the moment
# it boots a `fleet image` (or is switched to it by kexec) until its own system is installed.
# Nothing here is about one fleet or one machine, so it is the same for everybody and is built
# once: what a fleet adds comes in a layer on top (default.nix), and who the machine is in a third
# part, written by `fleet image` (default.nix).
#
# It has what an install needs and no more: a kernel with the drivers for disks, network cards and
# file systems, udev, networkd, sshd, Tailscale, Tailcat, Nix, and the fleet's own program
# (agent/). No Python, no Perl, no compiler, no login prompt. The tools that partition the disks
# come with the machine's own disk script.
{
  config,
  lib,
  pkgs,
  modulesPath,
  ...
}:
let
  modules = pkgs.callPackage ./modules.nix {
    inherit (config.boot.kernelPackages) kernel;
    aarch64 = pkgs.stdenv.hostPlatform.isAarch64;
  };
  slim = pkgs.callPackage ./slim.nix { inherit (pkgs) nix; };

  # What wired network cards need to work at all, or at full speed.
  firmware = pkgs.runCommand "fleet-installer-firmware" { } ''
    cd ${pkgs.linux-firmware}/lib/firmware && mkdir -p $out/lib/firmware
    for p in rtl_nic bnx2 bnx2x tigon intel/ice e100; do
      if [ -e "$p" ]; then cp -dR --no-preserve=mode --parents "$p" $out/lib/firmware/; fi
    done
    find $out -xtype l -delete
  '';
in
{
  imports = [
    (modulesPath + "/profiles/minimal.nix")
    (modulesPath + "/profiles/perlless.nix")
  ];
  system.forbiddenDependenciesRegexes = lib.mkForce [ ]; # default.nix checks the base; a layer may differ

  networking.hostName = lib.mkDefault "maintenance"; # until fleet-identity.service knows better
  system.stateVersion = config.system.nixos.release;

  # The newest kernel knows the newest hardware. ZFS (an extension) picks its own.
  boot.kernelPackages = lib.mkDefault pkgs.linuxPackages_latest;
  system.modulesTree = lib.mkForce ([ modules ] ++ config.boot.extraModulePackages);
  hardware.firmware = [ firmware ];
  hardware.firmwareCompression = "xz";
  # There is no first stage system: fleet's own program puts the two stores together and starts
  # this one (agent/init.go).
  boot.initrd.enable = false;
  boot.loader.grub.enable = false;
  fileSystems = lib.mkForce {
    "/" = {
      device = "tmpfs";
      fsType = "tmpfs";
    };
  };
  boot.swraid.enable = true;
  boot.swraid.mdadmConf = "PROGRAM ${pkgs.coreutils}/bin/true";
  # The kernel has every common file system (xfs and f2fs too); these are also checked and mounted
  # early. Tools to make them come with the machine's disk script.
  boot.supportedFilesystems = {
    btrfs = true;
    ext4 = true;
    vfat = true;
  };
  boot.kernelModules = [ "dm-raid" ];
  # Little memory goes further: what is not in use is compressed.
  boot.kernelParams = [
    "systemd.show_status=error"
    "zswap.enabled=1"
    "zswap.max_pool_percent=50"
    "zswap.compressor=zstd"
    # The dashboard is on the screen; servers are watched on their serial port.
    "console=tty0"
  ]
  ++ lib.optional pkgs.stdenv.hostPlatform.isAarch64 "console=ttyAMA0,115200"
  ++ [ "console=ttyS0,115200" ];
  boot.consoleLogLevel = 3;

  # Nothing is ever built, rebuilt or logged in to here.
  system.disableInstallerTools = true;
  system.switch.enable = false;
  environment.defaultPackages = lib.mkForce [ ];
  environment.corePackages = lib.mkForce (
    with pkgs;
    [
      bashInteractive
      coreutils
      gnugrep
      gnused
      gawk
      gnutar
      gzip
      zstd
      findutils
      less
      util-linux
      procps
      iproute2
      kmod
    ]
  );
  programs.nano.enable = false;
  programs.git.enable = lib.mkForce false;
  security.sudo.enable = false;
  security.polkit.enable = lib.mkForce false;
  security.pam.services.su.forwardXAuth = lib.mkForce false;
  environment.ldso32 = null;
  fonts.fontconfig.enable = false;
  i18n.supportedLocales = [ "C.UTF-8/UTF-8" ];
  i18n.defaultLocale = "C.UTF-8";
  services.dbus.implementation = "broker";
  services.dbus.dbusPackage = pkgs.dbus.override { systemdMinimal = config.systemd.package; };
  boot.bcache.enable = false;
  console.enable = false;
  services.userborn.enable = false;
  systemd.sysusers.enable = true;
  users.mutableUsers = false;
  users.allowNoPasswordLogin = true;
  users.users.root.initialHashedPassword = "*"; # no password fits, but the account is not locked
  systemd.coredump.enable = false;
  security.enableWrappers = false; # nobody but root is here
  systemd.suppressedSystemUnits = [
    "systemd-importd.service"
    "systemd-importd.socket"
    "systemd-boot-random-seed.service"
  ];
  services.lvm.enable = lib.mkDefault true;

  # ── Nix: receives the system, and fetches what it can by itself ─────────────
  nix.package = slim.nix;
  services.tailscale.package = lib.mkDefault slim.tailscale;
  systemd.services.register-nix-paths = {
    description = "Tell Nix what the store in memory holds";
    unitConfig.DefaultDependencies = false;
    wantedBy = [ "sysinit.target" ];
    before = [
      "sysinit.target"
      "shutdown.target"
      "nix-daemon.socket"
      "nix-daemon.service"
    ];
    after = [ "local-fs.target" ];
    conflicts = [ "shutdown.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = "${config.nix.package}/bin/nix-store --load-db < /nix/path-registration";
  };
  nix.channel.enable = false;
  nix.registry = lib.mkForce { };
  nix.nixPath = lib.mkForce [ ];
  nix.settings = {
    sandbox = false; # nothing is built here
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    connect-timeout = 5;
    log-lines = 25;
    flake-registry = "";
  };

  # ── Network: DHCP on whatever is plugged in, or what the machine had before kexec ─
  networking.useNetworkd = true;
  networking.useDHCP = false;
  networking.firewall.enable = false; # sshd is all that listens
  systemd.network.enable = true;
  systemd.network.wait-online.anyInterface = true;
  systemd.network.networks = {
    "98-wired" = {
      matchConfig.Type = "ether";
      matchConfig.Kind = "!*"; # a real card: no bridge, bond or tunnel
      networkConfig.DHCP = "yes";
      networkConfig.IPv6AcceptRA = true;
      dhcpV4Config.ClientIdentifier = "mac";
      dhcpV4Config.UseDomains = true;
    };
    "98-wireless" = {
      matchConfig.WLANInterfaceType = "station";
      networkConfig.DHCP = "yes";
      dhcpV4Config.RouteMetric = 1025;
    };
  };
  services.resolved.settings.Resolve = {
    LLMNR = false;
    MulticastDNS = false;
  };

  environment.systemPackages = [
    slim.nixos-facter # reads the hardware for the fleet repo
    pkgs.nixos-install
    pkgs.nixos-enter
    pkgs.jq
  ];

  services.openssh = {
    enable = true;
    settings = {
      UsePAM = false; # keys only: nothing for it to check
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "prohibit-password";
    };
    hostKeys = [
      {
        type = "ed25519";
        path = "/etc/ssh/ssh_host_ed25519_key";
      }
    ];
  };
}
