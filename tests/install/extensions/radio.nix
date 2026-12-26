# For the test: two simulated Wi-Fi cards. One is an access point, out of reach in a network of its
# own; the other is all the machine has.
{ pkgs, ... }:
let
  hostapd = pkgs.writeText "hostapd.conf" ''
    interface=wlan0
    driver=nl80211
    ssid=Office Net
    hw_mode=g
    channel=1
    wpa=2
    wpa_key_mgmt=WPA-PSK
    rsn_pairwise=CCMP
    wpa_passphrase=correct horse
  '';
in
{
  systemd.services.access-point = {
    wantedBy = [ "multi-user.target" ];
    before = [ "iwd.service" ];
    path = [
      pkgs.kmod
      pkgs.iproute2
      pkgs.iw
      pkgs.dnsmasq
      pkgs.hostapd
    ];
    serviceConfig.Type = "forking";
    script = ''
      modprobe mac80211_hwsim radios=2
      udevadm settle || true
      ip netns add ap
      dev=$(ls /sys/class/ieee80211 | head -n 1)
      link=$(ls /sys/class/ieee80211/$dev/device/net | head -n 1)
      iw phy "$dev" set netns name ap
      ip -n ap link set "$link" down
      ip -n ap link set "$link" name wlan0 || true
      ip -n ap addr add 10.9.8.1/24 dev wlan0
      ip netns exec ap hostapd -B ${hostapd}
      ip netns exec ap dnsmasq --conf-file=/dev/null --pid-file=/run/ap.pid --port=0 --interface=wlan0 --bind-interfaces --dhcp-range=10.9.8.10,10.9.8.20 --dhcp-leasefile=/run/ap.leases
    '';
  };
}
