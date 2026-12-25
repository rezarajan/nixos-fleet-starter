# The graphical session, unless fleet.desktop.enable is off (a server).
{
  config,
  lib,
  pkgs,
  ...
}:
lib.mkIf config.fleet.desktop.enable {
  # ── KDE Plasma 6: the closest thing to a Windows layout ─────────────────
  services.desktopManager.plasma6.enable = true;
  services.displayManager.sddm = {
    enable = true;
    wayland.enable = true;
  };

  # ── Sound, Bluetooth, printing, scanning ────────────────────────────────
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;
  };
  security.rtkit.enable = true;
  hardware.bluetooth.enable = true;

  services.printing = {
    enable = true;
    drivers = [ pkgs.gutenprint ];
  };
  services.avahi = {
    enable = true; # finds network printers automatically
    nssmdns4 = true;
    openFirewall = true;
  };
  hardware.sane.enable = true;

  # ── Fonts: metric-compatible with Windows and MS Office, so .docx layout survives ──
  fonts = {
    enableDefaultPackages = true;
    packages = with pkgs; [
      noto-fonts
      noto-fonts-color-emoji
      liberation_ttf # Arial, Times New Roman, Courier New
      carlito # Calibri
      caladea # Cambria
    ];
  };
}
