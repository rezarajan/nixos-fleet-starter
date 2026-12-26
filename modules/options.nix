# Every setting a fleet repo's data may hold: `fleet.*`. site.json sets them for every machine
# (as defaults), and a machine's host.json (hosts/managed/<name>/ or hosts/local/<name>/; in the
# first layout, its entry in hosts.json) for that machine. This file is the
# contract with every fleet repo ever made, so a repo keeps working across `nix flake update`:
#
#   - a new setting gets a default here, so a repo without it means what it meant before
#   - a setting is never renamed or removed silently: keep the old name working with
#     lib.mkRenamedOptionModule [ "fleet" "old" ] [ "fleet" "new" ] (or mkRemovedOptionModule,
#     which says what to do instead), in an `imports` list here
#
# Declarations only, so it also evaluates without a machine (mkFleet reads the fleet-wide
# settings that way), and `fleet set` lists every visible setting from it.
{ config, lib, ... }:
let
  inherit (lib) mkOption types;
  bool =
    default: description:
    mkOption {
      type = types.bool;
      inherit default description;
    };
  strs =
    description:
    mkOption {
      type = types.listOf types.str;
      default = [ ];
      inherit description;
    };
in
{
  options.fleet = {
    timeZone = mkOption {
      type = types.str;
      description = "The machines' time zone (IANA name, e.g. Europe/London)";
    };
    locale = mkOption {
      type = types.str;
      default = "en_US.UTF-8";
      description = "Language and formats";
    };
    keyboardLayout = mkOption {
      type = types.str;
      default = "us";
      description = "Keyboard layout";
    };
    deployUser = mkOption {
      type = types.str;
      default = "admin";
      description = "The admin account fleet and Colmena log in as (needs an SSH key)";
    };
    # A machine in hosts/managed/: whether only the fleet changes it. Machines in hosts/local/
    # are never sealed; a machine described in the old hosts.json is, unless it says otherwise.
    sealed = bool false "Only the fleet changes it, and it has no /etc/nixos. Off: the fleet sends its part to /etc/nixos, and you change the rest there";

    # Machines alike share their settings: site.json's tagged.<tag> applies to every machine with
    # that tag, over site.json's own and under the machine's (lib/machine.nix applies them).
    tags = strs "Labels for machines alike, e.g. server: they get site.json's tagged.<tag> settings, and fleet deploy @<tag> picks them";
    tagged = mkOption {
      type = types.attrsOf (types.attrsOf types.anything);
      default = { };
      internal = true; # not a setting itself: each tag is a target of its own (fleet set "tag <tag>")
      description = "Settings (fleet.*) of the machines with a tag, by tag (site.json only)";
    };

    secrets = {
      admins = strs "Age recipients (age1...) who can decrypt the secrets, the fleet seed included";
      agePlugins = strs "Age plugins your key needs (hardware keys), by name: yubikey, tpm, ...";
    };

    users = mkOption {
      default = { };
      description = "Every account, on every machine";
      type = types.attrsOf (
        types.submodule (
          { name, config, ... }:
          {
            options = {
              description = mkOption {
                type = types.str;
                default = name;
                description = "Display name";
              };
              admin = bool false "Administrator: sudo, and may use nix";
              password = bool (
                !config.admin
              ) "Log in with a password (default: yes for people, no for administrators)";
              sshKeys = strs "Public keys allowed to log in with SSH";
              extraGroups = strs "Extra groups, e.g. docker";
            };
          }
        )
      );
    };

    wifi = mkOption {
      default = { };
      description = "Wi-Fi networks the machines (and the installer) join at boot; passphrase: the secret wifi-<name>";
      type = types.attrsOf (
        types.submodule {
          options = {
            ssid = mkOption {
              type = types.str;
              description = "The network's name, as it appears on a phone";
            };
            hidden = bool false "The network does not broadcast its name";
          };
        }
      );
    };

    access = {
      tailscale = {
        enable = bool true "Reach it over the tailnet (Tailscale SSH)";
        tags = mkOption {
          type = types.listOf (types.strMatching "tag:[A-Za-z0-9-]+");
          default = [ "tag:fleet" ];
          description = "Tailnet tags of the keys fleet issues (tag:...): your OAuth client must have them";
        };
        clientId = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "Client ID of a federated identity: fleet then issues keys with a trusted issuer's token ($TS_ID_TOKEN)";
        };
      };
      ssh = {
        enable = bool false "OpenSSH, keys only";
        lan = bool false "OpenSSH also on the local network, not just the tailnet";
      };
      tailcat = {
        region = mkOption {
          type = types.nullOr types.ints.positive;
          default = null;
          description = "Relay region in Tailcat addresses (fixed once machines exist)";
        };
        provisioning = bool true "Second way in while fleet provisions a machine";
        fallback = bool false "Break-glass access when every remote path is down";
        fallbackAfter = mkOption {
          type = types.ints.positive;
          default = 600;
          description = "Seconds all remote paths must be down before the fallback starts";
        };
        generation = mkOption {
          type = types.ints.positive;
          default = 1;
          description = "Raise to rotate the machine's Tailcat key (and so its address)";
        };
        allowedClients = strs "Extra Tailcat client keys (nodekey:...) allowed to connect";
        fleetClient = mkOption {
          type = types.nullOr types.str;
          default = null;
          internal = true;
          description = "The fleet's Tailcat client key, from hosts/<name>/identity.json (set by mkFleet)";
        };
      };
      address = mkOption {
        type = types.nullOr (types.strMatching "[A-Za-z0-9.-]+");
        default = null;
        description = "Where OpenSSH reaches it when its name alone does not (no tailnet): a DNS name or IPv4 address";
      };
      remote = mkOption {
        type = types.bool;
        readOnly = true;
        default = config.fleet.access.tailscale.enable || config.fleet.access.ssh.enable;
        description = "Whether any remote access path is on (false: in person only)";
      };
    };

    system = mkOption {
      type = types.nullOr (
        types.enum [
          "x86_64-linux"
          "aarch64-linux"
        ]
      );
      default = null;
      description = "CPU architecture, once known (until then it is listed for both)";
    };
    disk = {
      manage = bool true "Partition and format the disk (off to keep an existing one: fleet adopt)";
      encrypt = bool true "Encrypt the disk (off where nobody can type a passphrase at boot)";
      layout = mkOption {
        type = types.enum [
          "standard"
          "custom"
        ];
        default = "standard";
        description = "standard: one disk, btrfs with snapshots. custom: the disko.devices in its configuration.nix (RAID, several disks, ZFS)";
      };
      bootMode = mkOption {
        type = types.enum [
          "uefi"
          "bios"
        ];
        default = if config.hardware.facter.detected.uefi.supported then "uefi" else "bios";
        defaultText = "from the hardware report";
        description = "Firmware type (default: from its hardware report)";
      };
      device = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "The disk to wipe, e.g. /dev/disk/by-id/... (default: the largest internal one)";
      };
    };
    boot.loader = mkOption {
      type = types.enum [
        "limine"
        "systemd-boot"
        "grub"
      ];
      default = "limine";
      description = "Boot loader (fixed at install time)";
    };
    installer = {
      extensions = strs "Layers of its installer image: wifi (on by itself when there are networks), drivers, zfs, bcachefs, or your own (extensions/<name>.nix); fleet factory lists them";
      kernelParams = strs "Kernel parameters of its installer image, e.g. ip=... for a network without DHCP";
    };
    identity.generation = mkOption {
      type = types.ints.positive;
      default = 1;
      description = "Raise to rotate the machine's identity key";
    };
    desktop.enable = bool true "KDE Plasma and the desktop apps (off: a server, with no graphical session)";
    graphics.virtual3d = mkOption {
      type = types.nullOr types.bool;
      default = null;
      description = "VMs: the virtual GPU has 3D (default: detected at boot)";
    };
    browser.chromeFlags = strs "Extra Chrome flags";
  };
}
