{
  config,
  lib,
  pkgs,
  ...
}:
let
  # False on an existing install that keeps its own disks and bootloader (see README).
  # Nor with a disk layout of its own (disk.layout = "custom"): it may not be btrfs.
  managed = config.fleet.disk.manage && config.fleet.disk.layout == "standard";
in
{
  # ── Boot ────────────────────────────────────────────────────────────────
  # The bootloader is set in boot.nix.
  boot.tmp.cleanOnBoot = true;

  # ── Storage health ──────────────────────────────────────────────────────
  zramSwap.enable = true;
  services.btrfs.autoScrub = lib.mkIf managed {
    enable = true;
    interval = "monthly";
    fileSystems = [ "/" ];
  };
  services.fstrim.enable = true;

  # Snapshots, so "I deleted my file" and "something changed under /etc" have a fix. They live
  # on the same disk, so they are NOT a backup (see README). Needs the btrfs layout from
  # disk.nix, so only on machines this repo partitioned.
  #
  #   home   /home: people's files                 snapper -c home list
  #   root   /: system state (/etc, /var/lib, /root; the Nix store and /var/log are separate
  #          subvolumes and not included)           snapper list
  services.snapper.configs = lib.mkIf managed (
    let
      timeline = {
        TIMELINE_CREATE = true;
        TIMELINE_CLEANUP = true;
        TIMELINE_LIMIT_HOURLY = "12";
        TIMELINE_LIMIT_DAILY = "14";
        TIMELINE_LIMIT_WEEKLY = "8";
        TIMELINE_LIMIT_MONTHLY = "6";
        TIMELINE_LIMIT_YEARLY = "0";
      };
    in
    {
      home = timeline // {
        SUBVOLUME = "/home";
      };
      root = timeline // {
        SUBVOLUME = "/";
      };
    }
  );
  # /home's snapshots have their own subvolume (disk.nix). Root's live in /.snapshots, a
  # subvolume nested in @ ("v" creates a btrfs subvolume), so they are not part of the
  # snapshots themselves. Created at boot, so machines installed earlier get it too.
  systemd.tmpfiles.rules = lib.mkIf managed [ "v /.snapshots 0750 root root -" ];

  # ── Nix: unattended and self-cleaning ───────────────────────────────────
  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    auto-optimise-store = true;
    # Only admins may talk to the nix daemon. Regular users cannot install or build anything.
    allowed-users = [ "@wheel" ];
    # trusted-users (the admins) is set in users.nix.
  };
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };

  # ── Locale ──────────────────────────────────────────────────────────────
  time.timeZone = config.fleet.timeZone;
  i18n.defaultLocale = config.fleet.locale;
  services.xserver.xkb.layout = config.fleet.keyboardLayout;
  console.useXkbConfig = true;

  # ── Networking and remote access ────────────────────────────────────────
  networking.networkmanager.enable = true;
  networking.firewall.enable = true;
  services.resolved.enable = true; # lets Tailscale MagicDNS names resolve

  # OpenSSH only if this machine's access settings ask for it (modules/access.nix). Keys only,
  # no root, and on the tailnet only unless access.ssh.lan is set.
  services.openssh = lib.mkIf config.fleet.access.ssh.enable {
    enable = true;
    openFirewall = config.fleet.access.ssh.lan;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
  };
  networking.firewall.interfaces."tailscale0".allowedTCPPorts = lib.mkIf (
    config.fleet.access.ssh.enable && config.fleet.access.tailscale.enable
  ) [ 22 ];

  security.sudo.wheelNeedsPassword = false; # admin is key-only; Colmena needs non-interactive sudo

  # ── Housekeeping ────────────────────────────────────────────────────────
  services.fwupd.enable = lib.mkDefault true; # BIOS/SSD firmware updates (off in VMs)
  services.journald.settings.Journal.SystemMaxUse = "500M";
  environment.systemPackages = with pkgs; [
    git
    htop
    pciutils
    usbutils
  ];
}
