{
  description = "NixOS workstation fleet template: KDE Plasma desktops, provisioned and managed remotely";

  # This repo is a TEMPLATE. It holds no real machines, keys or secrets. Your fleet lives in
  # a private repo that imports this one and calls `lib.mkFleet` (see README, or start one
  # with `nix flake init -t <this repo>`).

  inputs = {
    # Current stable release. pdfcraft, wordcraft and gridcraft are all in it.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    colmena = {
      url = "github:zhaofengli/colmena";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The kexec installer that `fleet install` builds on (installer/).
    nixos-images = {
      url = "github:nix-community/nixos-images";
      inputs.nixos-stable.follows = "nixpkgs";
      inputs.nixos-unstable.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{ self, nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      lib = nixpkgs.lib;
      mkFleet = import ./lib/mkFleet.nix { inherit inputs; };
      guide = self.packages.${system}.guide;

      # A fleet repo from the first release (tests/fleet): every later release must still
      # evaluate it unchanged. Never edit it to fit a change; that is what it guards against.
      example = mkFleet {
        root = ./tests/fleet;
        modules = [ { sops.validateSopsFiles = false; } ]; # its secrets are placeholders
      };
    in
    {
      lib = { inherit mkFleet; };

      # `nix run github:rezarajan/nixos-fleet-starter` (or `nix run fleet`, with the name in your
      # flake registry): in a fleet repo, that repo's own `fleet`, starting version control
      # first if it has none (Nix needs it); anywhere else, the guide's `new`.
      packages.${system} = {
        guide = import ./lib/guide.nix { inherit pkgs; };
        default = pkgs.writeShellApplication {
          name = "fleet";
          runtimeInputs = [
            pkgs.nix
            pkgs.coreutils
          ];
          text = ''
            d=$PWD
            while [ "$d" != / ] && [ ! -f "$d/site.json" ]; do d=$(dirname "$d"); done
            [ -f "$d/site.json" ] || exec ${guide}/bin/fleet-guide new "$@"
            cd "$d"
            [ -e .git ] || [ -d .jj ] || ${guide}/bin/fleet-guide init --yes
            exec nix run "$d#fleet" -- "$@"
          '';
        };
      };
      apps.${system}.default = {
        type = "app";
        program = "${self.packages.${system}.default}/bin/fleet";
      };

      templates.default = {
        path = ./template;
        description = "A private fleet repo: site.json, hosts.json, hosts/, secrets/";
        welcomeText = ''
          Fleet repo created. Next, from inside it:

              nix run github:rezarajan/nixos-fleet-starter
              (or `nix run fleet`, after `nix registry add fleet github:rezarajan/nixos-fleet-starter`)

          It starts version control (Nix needs it), then walks you through setup, adding and
          installing machines, and day-to-day work. By hand instead: `git init && git add -A`
          (or `jj git init --colocate && jj st`), then `nix develop`, then `fleet`.
        '';
      };

      # `nix flake check` evaluates the example fleet's machine (every boot loader too), the
      # installer and the template's settings, and builds the guide (shellcheck). Nothing else
      # is built: the machines are checked by evaluating them.
      checks.${system} =
        let
          c = example.nixosConfigurations.pc.config;
          drv = name: d: pkgs.writeText name (builtins.unsafeDiscardOutputDependency d.drvPath);
        in
        {
          # The disk is chosen from the hardware report, Limine is the default loader, the
          # fleet's Wi-Fi is joined, and a machine's own setting wins over site.json's.
          example-defaults =
            assert c.disko.devices.disk.main.device == "/dev/disk/by-id/nvme-Example_SSD_123";
            assert c.boot.loader.limine.enable;
            assert c.networking.networkmanager.ensureProfiles.profiles ? fleet-wifi-office;
            assert c.fleet.access.ssh.enable && !c.fleet.disk.encrypt;
            pkgs.writeText "example-defaults" "ok";
          example-host = drv "example-host" c.system.build.toplevel;
          # Every supported boot loader on the firmware it supports evaluates to a full system.
          boot-loaders = pkgs.writeText "boot-loaders" (
            lib.concatMapStringsSep "\n"
              (
                v:
                builtins.unsafeDiscardOutputDependency
                  (example.nixosConfigurations.pc.extendModules { modules = [ { fleet = v; } ]; })
                  .config.system.build.toplevel.drvPath
              )
              [
                {
                  boot.loader = "limine";
                  disk.bootMode = "uefi";
                }
                {
                  boot.loader = "limine";
                  disk.bootMode = "bios";
                }
                {
                  boot.loader = "systemd-boot";
                  disk.bootMode = "uefi";
                }
                {
                  boot.loader = "grub";
                  disk.bootMode = "uefi";
                }
                {
                  boot.loader = "grub";
                  disk.bootMode = "bios";
                }
              ]
          );
          installer = drv "installer" example.packages.${system}.installer;
          # The template's settings are all real settings, with valid values.
          template =
            let
              t = (mkFleet { root = ./template; }).nixosConfigurations.example-pc.config.fleet;
            in
            builtins.deepSeq [
              t.timeZone
              t.locale
              t.keyboardLayout
              t.deployUser
              t.users
              t.wifi
              t.access
              t.secrets
              t.disk.encrypt
            ] (pkgs.writeText "template" "ok");
          inherit guide;
        };

      # For working on the template itself.
      devShells.${system}.default = example.devShells.${system}.default;

      formatter.${system} = pkgs.nixfmt-rfc-style;
    };
}
