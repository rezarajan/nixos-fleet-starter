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
    inputs@{ nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      mkFleet = import ./lib/mkFleet.nix { inherit inputs; };

      # The skeleton from template/, filled with placeholder values. Only used to check that
      # the template evaluates; it is never deployed.
      templateSite = import ./template/site.nix;
      example = mkFleet {
        site = nixpkgs.lib.recursiveUpdate templateSite {
          timeZone = "UTC";
          users.admin.sshKeys = [ "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPlaceholderPlaceholderPlaceholderPlace example" ];
          access.tailcat.allowedClients = [ "nodekey:0000000000000000000000000000000000000000000000000000000000000000" ];
          access.tailcat.region = 1;
          # Exercises the Wi-Fi path in the example host and the installer.
          wifi.office.ssid = "Office Wi-Fi";
        };
        hosts = import ./template/hosts.nix;
        hostsDir = ./template/hosts;
        secretsFile = ./template/secrets/common.yaml.example;
        modules = [
          (
            { lib, ... }:
            {
              sops.validateSopsFiles = false;
              hardware.facter.reportPath = lib.mkForce null;
              hardware.facter.report = lib.mkForce {
                version = 1;
                system = system;
                virtualisation = "none";
                uefi.supported = true;
                hardware.cpu = [ { architecture = "x86_64"; vendor_name = "GenuineIntel"; } ];
                hardware.disk = [
                  {
                    sysfs_device_link = "/devices/pci0000:00/0000:00:1d.0/nvme";
                    unix_device_names = [ "/dev/disk/by-id/nvme-Example_SSD_123" "/dev/nvme0n1" ];
                    resources = [ { type = "size"; unit = "sectors"; value_1 = 1000215216; value_2 = 512; } ];
                  }
                ];
              };
            }
          )
        ];
      };
    in
    {
      lib = { inherit mkFleet; };

      templates.default = {
        path = ./template;
        description = "A private fleet repo: site.nix, hosts/, secrets/";
        welcomeText = ''
          Fleet repo created. Next: edit flake.nix (the template URL), site.nix, .sops.yaml,
          then `nix develop` and follow the README of the template repo.
        '';
      };

      # `nix flake check` evaluates the example host and the installer, and makes sure no
      # real config has crept into this template repo.
      checks.${system} = {
        # The disk is chosen from the hardware report, and Limine is the default loader.
        example-defaults =
          let
            c = example.nixosConfigurations.example-pc.config;
          in
          assert c.machine.disk.device == "/dev/disk/by-id/nvme-Example_SSD_123";
          assert c.machine.boot.loader == "limine";
          assert c.boot.loader.limine.enable;
          assert c.networking.networkmanager.ensureProfiles.profiles ? fleet-wifi-office;
          pkgs.writeText "example-defaults" "ok";
        # Every supported boot loader on the firmware it supports evaluates to a full system.
        boot-loaders =
          let
            variant =
              loader: mode:
              (example.nixosConfigurations.example-pc.extendModules {
                modules = [
                  {
                    machine.boot.loader = loader;
                    machine.disk.bootMode = mode;
                  }
                ];
              }).config.system.build.toplevel.drvPath;
          in
          pkgs.writeText "boot-loaders" (
            builtins.unsafeDiscardOutputDependency (
              nixpkgs.lib.concatStringsSep "\n" [
                (variant "limine" "uefi")
                (variant "limine" "bios")
                (variant "systemd-boot" "uefi")
                (variant "grub" "uefi")
                (variant "grub" "bios")
              ]
            )
          );
        example-host = pkgs.writeText "example-host" (builtins.unsafeDiscardOutputDependency example.nixosConfigurations.example-pc.config.system.build.toplevel.drvPath);
        installer = pkgs.writeText "installer" (builtins.unsafeDiscardOutputDependency example.packages.${system}.installer.drvPath);
        no-real-config = pkgs.runCommand "no-real-config" { } ''
          cd ${./.}
          bad=$(find . \( -path ./template -prune \) -o \( -name '*.yaml' -path '*/secrets/*' ! -name '*.example' -print \) -o \( -name '.sops.yaml' -print \) -o \( -path '*/extra/*' -print \))
          if [ -n "$bad" ]; then
            echo "Real config found in the template repo (move it to your private fleet repo):" >&2
            echo "$bad" >&2
            exit 1
          fi
          touch $out
        '';
      };

      # For working on the template itself.
      devShells.${system}.default = example.devShells.${system}.default;

      formatter.${system} = pkgs.nixfmt-rfc-style;
    };
}
