# Wi-Fi for the fleet installer, so a PC with no network cable can be installed: booted from a
# `fleet image` stick, or switched to the installer by kexec while it is on Wi-Fi.
#
# Joins every network in site.json's `wifi`, with the passphrases from the encrypted secrets
# (`wifi-<name>`). The installer decrypts them with the machine's identity key, the same way
# it decrypts the Tailscale auth key: the stick and the Nix store only hold them encrypted.
#
# Only when the fleet has Wi-Fi networks: then it also carries Wi-Fi firmware (about 200 MB
# more, compressed), as the installer has none otherwise. Wired-only fleets get the installer as before.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  networks = config.fleet.wifi;

  # Firmware for the common Wi-Fi chips only: Intel, Realtek, MediaTek, Qualcomm Atheros and
  # Broadcom. All of linux-firmware would be about 2 GB in RAM.
  wifiFirmware = pkgs.runCommand "fleet-wifi-firmware" { } ''
    cd ${pkgs.linux-firmware}/lib/firmware
    mkdir -p $out/lib/firmware
    for p in iwlwifi-* intel/iwlwifi rtw88 rtw89 rtlwifi mediatek/mt7* mediatek/WIFI_* \
             ath9k_htc ath10k ath11k ath12k brcm cypress; do
      if [ -e "$p" ] || [ -L "$p" ]; then cp -dR --no-preserve=mode --parents "$p" $out/lib/firmware/; fi
    done
    # Links into firmware that was left out would point nowhere.
    find $out -xtype l -delete
  '';

  # One line per network for the script below: hidden (0/1), passphrase file, SSID (the rest).
  networkLines = lib.concatStrings (
    lib.mapAttrsToList (
      name: net:
      "${if net.hidden then "1" else "0"} ${config.sops.secrets."wifi-${name}".path} ${net.ssid}\n"
    ) networks
  );
in
lib.mkIf (networks != { }) {
  hardware.firmware = [ wifiFirmware ];
  hardware.wirelessRegulatoryDatabase = true;

  # iwd joins the network; networkd's wireless DHCP profile (from nixos-images) configures it.
  networking.wireless.iwd = {
    enable = true;
    settings = {
      Network.EnableIPv6 = true;
      Settings.AutoConnect = true;
    };
  };

  sops.secrets = lib.mapAttrs' (name: _: lib.nameValuePair "wifi-${name}" { }) networks;

  # iwd's network files, written from the decrypted passphrases at boot. iwd names each file
  # after the SSID, or "=" and its hex bytes when the SSID has other characters.
  systemd.services.fleet-wifi = {
    description = "Write the fleet's Wi-Fi networks for iwd";
    before = [ "iwd.service" ];
    wantedBy = [ "iwd.service" ];
    path = [
      pkgs.coreutils
      pkgs.gnugrep
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      UMask = "0077";
    };
    script = ''
      mkdir -p /var/lib/iwd
      while read -r hidden secret ssid; do
        [ -r "$secret" ] || { echo "no passphrase for Wi-Fi network $ssid (set-secret value wifi-<name>)" >&2; continue; }
        if printf '%s' "$ssid" | LC_ALL=C grep -qx '[A-Za-z0-9 _-]*'; then
          file=$ssid
        else
          file="=$(printf '%s' "$ssid" | od -An -tx1 | tr -d ' \n')"
        fi
        {
          echo '[Security]'
          printf 'Passphrase=%s\n' "$(cat "$secret")"
          if [ "$hidden" = 1 ]; then printf '[Settings]\nHidden=true\n'; fi
        } > "/var/lib/iwd/$file.psk"
      done <<'EOF'
      ${networkLines}EOF
    '';
  };
}
