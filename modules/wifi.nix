# Wi-Fi networks a machine joins on its own, at boot, before anyone logs in.
#
# Declared once in site.json (`wifi.<name>.ssid`; a machine can set its own `wifi` in hosts.json,
# `{}` for none); each passphrase is the sops secret
# `wifi-<name>` (`set-secret value wifi-<name>`). The machine decrypts it with its own identity
# key, like the Tailscale auth key, so nobody types a Wi-Fi password at the machine. The same
# networks are joined by the fleet installer (installer/wifi.nix), so a PC with no network cable
# can be installed from a USB stick and stays reachable after it reboots into the new system.
#
# NetworkManager profiles are system-wide: they connect at boot, and people can still add their
# own networks from the desktop. WPA2/WPA3-Personal (passphrase) only; 802.1X (enterprise) is not
# covered.
{ config, lib, ... }:
let
  networks = config.fleet.wifi;
  envName = name: "FLEET_WIFI_" + lib.toUpper (lib.replaceStrings [ "-" ] [ "_" ] name);
in
{
  config = lib.mkIf (networks != { }) {
    assertions = [
      {
        assertion = lib.all (n: builtins.match "[a-z0-9][a-z0-9-]*" n != null) (lib.attrNames networks);
        message = "Wi-Fi network names (the keys of `wifi` in site.json) may only use a-z, 0-9 and -.";
      }
    ];

    sops.secrets = lib.mapAttrs' (name: _: lib.nameValuePair "wifi-${name}" { }) networks;
    # NetworkManager reads the passphrases from this file (root only), never from the Nix store.
    sops.templates."fleet-wifi.env".content = lib.concatStrings (
      lib.mapAttrsToList (name: _: "${envName name}=${config.sops.placeholder."wifi-${name}"}\n") networks
    );

    networking.networkmanager.ensureProfiles = {
      environmentFiles = [ config.sops.templates."fleet-wifi.env".path ];
      profiles = lib.mapAttrs' (
        name: net:
        lib.nameValuePair "fleet-wifi-${name}" {
          connection = {
            id = "fleet-${name}";
            type = "wifi";
            autoconnect = true;
          };
          wifi = {
            mode = "infrastructure";
            inherit (net) ssid;
            hidden = lib.boolToString net.hidden;
          };
          wifi-security = {
            key-mgmt = "wpa-psk";
            psk = "$" + envName name;
          };
          ipv4.method = "auto";
          ipv6.method = "auto";
        }
      ) networks;
    };
  };
}
