# Wi-Fi in maintenance mode, for machines with no network cable: the drivers, iwd, and the firmware
# of the common chips. Which networks to join, with their passphrases, comes with the machine's
# identity (maintenance.nix), not in this layer. On by itself when site.json has Wi-Fi networks.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  drivers = pkgs.runCommand "fleet-wifi-modules" { } ''
    cd ${lib.getOutput "modules" config.boot.kernelPackages.kernel}/lib/modules/*
    to=$out/lib/modules/$(basename "$PWD")
    mkdir -p "$to"
    cp -r --no-preserve=mode --parents kernel/drivers/net/wireless kernel/net/wireless kernel/net/mac80211 "$to"
  '';

  # The firmware the drivers name. Intel's name only the newest version they know, and take an
  # older one if that is missing: the two newest up to there. Qualcomm's boards file goes with the
  # firmware without being named.
  firmware = pkgs.runCommand "fleet-wifi-firmware" { nativeBuildInputs = [ pkgs.kmod ]; } ''
    find ${drivers} -name '*.ko*' -exec modinfo -F firmware {} + | sort -u > named
    from=${pkgs.linux-firmware}/lib/firmware
    mkdir -p $out/lib/firmware
    cd $from
    {
      grep -v '^\(intel/iwlwifi/\)\?iwlwifi-.*ucode$' $NIX_BUILD_TOP/named | while read -r f; do
        for m in $f; do
          if [ -e "$m" ]; then echo "$m"; fi
          case $m in
            ath1*k/*) find "$(dirname "$m")" -maxdepth 1 \( -name 'board*' -o -name 'regdb*' -o -name 'firmware-*' -o -name '*.bin' -o -name '*.mbn' \) ;;
          esac
        done
      done
      sed -n 's|^\(intel/iwlwifi/\)\?\(iwlwifi-.*\)-c\?\([0-9]*\)\.ucode$|\2 \3|p' $NIX_BUILD_TOP/named | sort -k1,1 -k2,2nr | sort -u -k1,1 | while read -r card newest; do
        for f in "$card"-*.ucode; do
          v=''${f##*-}; v=''${v%.ucode}; v=''${v#c}
          if [ -e "$f" ] && [ "$v" -le "$newest" ] 2>/dev/null; then echo "$v $f"; fi
        done | sort -nr | head -n 2 | cut -d' ' -f2
        if [ -e "$card.pnvm" ]; then echo "$card.pnvm"; fi
      done
    } | grep -v -e '^ath1[012]k/\(IPQ\|QCN\|QCA4019\|QCA9888\|QCA99X0\|QCA9984\)' -e '^mediatek/mt798[168]' -e '^mediatek/mt799' |
      sort -u | xargs -d '\n' cp -rL --no-preserve=mode --parents -t $out/lib/firmware/
  '';
in
{
  boot.extraModulePackages = [ drivers ];
  hardware.firmware = [ firmware ];
  hardware.wirelessRegulatoryDatabase = true;

  # iwd joins the network; networkd (base.nix) configures it.
  networking.wireless.iwd = {
    enable = true;
    settings = {
      Network.EnableIPv6 = true;
      Settings.AutoConnect = true;
    };
  };
  systemd.services.fleet-wifi = {
    description = "The fleet's Wi-Fi networks";
    before = [ "iwd.service" ];
    wantedBy = [ "iwd.service" ];
    unitConfig.ConditionPathExists = "/var/lib/fleet-carry/wifi";
    serviceConfig.Type = "oneshot";
    script = ''
      mkdir -p -m 700 /var/lib/iwd
      install -m 600 /var/lib/fleet-carry/wifi/* /var/lib/iwd/
    '';
  };
}
