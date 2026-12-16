{
  config,
  lib,
  pkgs,
  ...
}:
{
  options.machine.browser.chromeFlags = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    example = [ "--ignore-gpu-blocklist" ];
    description = ''
      Extra command-line flags for Google Chrome on this machine. The flags for how the
      machine draws (GPU, virtual GPU, software) are added at every start; see apps.nix.
    '';
  };

  config =
    let
      base = pkgs.google-chrome.override {
        commandLineArgs = lib.concatStringsSep " " config.machine.browser.chromeFlags;
      };
      # Chrome, with flags chosen at every start from how the machine draws
      # (/run/fleet/graphics, see virtualisation.nix):
      #   virgl     a VM with a 3D virtual GPU: use it (Chrome blocklists virgl)
      #   software  a VM without one: render everything with Chrome's own SwiftShader. Mesa's
      #             software OpenGL makes Chrome's GPU process crash until Chrome turns
      #             graphics off, WebGL included. Software WebGL exposes more code to web
      #             content ("unsafe"), so it is only used where there is no GPU.
      #   absent    a physical machine: Chrome's defaults
      # The menu entries are pointed at this launcher, not at the plain one.
      chrome = pkgs.symlinkJoin {
        # Same name as Chrome, so the unfree allow-list above covers it.
        name = "google-chrome-${base.version}";
        paths = [ base ];
        nativeBuildInputs = [ pkgs.makeWrapper ];
        postBuild = ''
          for bin in google-chrome google-chrome-stable; do
            wrapProgram $out/bin/$bin --run '
              case "$(cat /run/fleet/graphics 2>/dev/null)" in
                virgl) set -- --ignore-gpu-blocklist "$@" ;;
                software) set -- --use-angle=swiftshader --enable-unsafe-swiftshader "$@" ;;
              esac'
          done
          for f in $out/share/applications/*.desktop; do
            src=$(readlink -f "$f"); rm "$f"
            sed "s|${base}/bin/|$out/bin/|g" "$src" > "$f"
          done
        '';
        inherit (base) meta;
      };
    in
    {
      # The only unfree software on these machines. Everything else must be free, or the
      # build fails, so nothing proprietary can sneak in.
      nixpkgs.config.allowUnfreePredicate =
        pkg:
        builtins.elem (lib.getName pkg) [
          "google-chrome"
          "nvidia-x11"
          "nvidia-kernel-modules" # closed modules, used by the legacy (GTX 10-series and older) driver
          "nvidia-settings"
          "nvidia-persistenced"
          "prl-tools" # Parallels guest tools, only if the VM is on Parallels
        ];

      environment.systemPackages = with pkgs; [
        # Document suite (ArtCraft): all in nixpkgs, no custom packaging.
        pdfcraft # PDF viewer/editor
        wordcraft # word processor (.docx)
        gridcraft # spreadsheets (.xlsx)

        chrome

        # Everyday extras
        vlc
        kdePackages.gwenview
        kdePackages.ark
        kdePackages.kcalc
        ghostty # terminal (GPU-accelerated; falls back to software rendering in VMs)
      ];

      # Video recording. Spectacle (built into Plasma) can also record the screen.
      programs.obs-studio = {
        enable = true;
        enableVirtualCamera = true;
      };

      # Chrome policies: the browser comes configured, and users cannot disable them.
      programs.chromium = {
        enable = true;
        extraOpts = {
          DefaultBrowserSettingEnabled = false;
          MetricsReportingEnabled = false;
          BrowserSignin = 0;
          ExtensionInstallForcelist = [
            # uBlock Origin
            "cjpalhdlnbpafiamejdnhcphjbkeiagm;https://clients2.google.com/service/update2/crx"
          ];
        };
      };

      # Open the right program for each file type.
      xdg.mime.defaultApplications = {
        "application/pdf" = "ai.storyteller.pdfcraft.desktop";
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document" =
          "ai.storyteller.wordcraft.desktop";
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" =
          "ai.storyteller.gridcraft.desktop";
        "x-scheme-handler/http" = "google-chrome.desktop";
        "x-scheme-handler/https" = "google-chrome.desktop";
        "text/html" = "google-chrome.desktop";
      };
    };
}
