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
      layout = mkFleet { root = ./tests/layout; };
    in
    {
      # mkFleet: a fleet repo's flake. mkMachine: a machine's /etc/nixos (lib/machine.nix).
      lib = {
        inherit mkFleet;
        inherit (import ./lib/machine.nix { inherit inputs; }) mkMachine;
      };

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
        description = "A private fleet repo: site.json, hosts/managed, hosts/local, secrets/";
        welcomeText = ''
          Fleet repo created. Next:

              cd <the folder> && nix run

          It opens the guided fleet: run init (version control: Nix needs it), then setup.
          After that it walks you through adding and installing machines, and day-to-day work.
        '';
      };

      # `nix flake check` evaluates the example fleet's machine (every boot loader too), the
      # installer and the template's settings, and builds the guide (shellcheck). Nothing else
      # is built: the machines are checked by evaluating them.
      checks.${system} =
        let
          c = example.nixosConfigurations.pc.config;
          drv = name: d: pkgs.writeText name (builtins.unsafeDiscardOutputDependency d.drvPath);
          # Tailcat's relay regions come from tailcat.dev, and builds are offline: its cache, seeded.
          seedTailcat = cache: ''
            mkdir -p ${cache}/tailcat
            cp ${./tests/tailcat-derpmap.json} "${cache}/tailcat/derpmap-https%3A%2F%2Ftailcat.dev%2Fderpmap.json.json"
          '';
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
          # The template's settings are all real settings, with valid values. Its machine has no
          # hardware yet: it has its fleet commands, but no system for Nix or Colmena to build.
          template =
            let
              t = mkFleet { root = ./template; };
            in
            assert t.nixosConfigurations == { } && !(t.packages.${system} ? example-pc);
            t.checks.${system}.settings;
          # The fleet repo's own `nix flake check`, as a fleet repo runs it after an update.
          example-checks = pkgs.linkFarm "example-checks" example.checks.${system};
          # Every machine's keys are derived from the fleet seed: an update (of this repo, nixpkgs,
          # python's cryptography or ssh-to-age) must derive the very same ones, or every machine
          # loses its identity, its secrets and its Tailcat address.
          identity =
            pkgs.runCommand "identity"
              {
                nativeBuildInputs = [
                  example.legacyPackages.${system}.fleet.steps.fleet-derive
                  pkgs.ssh-to-age
                ];
              }
              ''
                mkdir id && printf '%064d\n' 0 | sed 's/0/a/g' | fleet-derive pc 1 1 301 id
                { cat id/ssh_host_ed25519_key.pub; ssh-to-age <id/ssh_host_ed25519_key.pub
                  cat id/provision_key.pub id/tailcat/client.pub id/tailcat/server.private.json; echo; } >got
                diff -u ${./tests/identity/expected} got && touch $out
              '';
          # The secrets `fleet secret` asks for are the ones the machines declare (sops.secrets),
          # with a machine's own users, Wi-Fi and access settings (tests/secrets).
          # Also: a machine's commands evaluate before its hardware is known (install records it).
          secrets =
            let
              f = mkFleet {
                root = ./tests/secrets;
                modules = [ { sops.validateSopsFiles = false; } ];
              };
              got = lib.concatLines (
                builtins.seq f.legacyPackages.${system}.fleet.hosts.pc.install.drvPath
                  f.legacyPackages.${system}.fleet.secrets
              );
            in
            pkgs.runCommand "secrets" { nativeBuildInputs = [ pkgs.diffutils ]; } ''
              diff -u ${./tests/secrets/expected} ${pkgs.writeText "got" got} && touch $out
            '';
          inherit guide; # builds the app (fleet-tui), whose tests press keys on its forms
          # The layout (tests/layout): sealed and open machines in hosts/managed, one in hosts/local,
          # shared/, and a machine of the first layout (hosts.json) beside them. Each evaluates;
          # Colmena gets the sealed ones only; nothing deploys the local one.
          layout =
            assert
              lib.attrNames layout.colmenaHive.nodes == [
                "old"
                "server"
              ];
            assert
              lib.mapAttrs (_: f: [
                f.kind
                f.sealed
              ]) layout.legacyPackages.${system}.fleet.facts == {
                kiosk = [
                  "local"
                  false
                ];
                laptop = [
                  "managed"
                  false
                ];
                old = [
                  "legacy"
                  true
                ];
                server = [
                  "managed"
                  true
                ];
              };
            pkgs.linkFarm "layout" layout.checks.${system};
          # `fleet migrate` (fleet-config migrate) moves tests/fleet, a repo of the first layout, to
          # tests/migrated, file for file, and its machine builds the very same system after.
          migrate =
            let
              migrated = mkFleet {
                root = ./tests/migrated;
                modules = [ { sops.validateSopsFiles = false; } ];
              };
              drvOf = f: f.nixosConfigurations.pc.config.system.build.toplevel.drvPath;
            in
            assert drvOf migrated == drvOf example;
            pkgs.runCommand "migrate"
              {
                nativeBuildInputs = [
                  guide.fleetConfig
                  pkgs.diffutils
                ];
              }
              ''
                cp -r --no-preserve=mode ${./tests/fleet} repo && cd repo
                fleet-config migrate
                diff -r . ${./tests/migrated} && touch $out
              '';
          # A machine's /etc/nixos (fleet export) is tests/layout-export/laptop, file for file, and
          # builds the very system the fleet repo builds for it: `nixos-rebuild switch` on the
          # machine and `fleet deploy` give the same result.
          export =
            let
              same =
                a: b: a.config.system.build.toplevel.drvPath == b.config.system.build.toplevel.drvPath;
              onMachine = (self.lib.mkMachine { root = ./tests/layout-export/laptop; }).nixosConfigurations.laptop;
            in
            assert same onMachine layout.nixosConfigurations.laptop;
            pkgs.runCommand "export" { nativeBuildInputs = [ pkgs.diffutils ]; } ''
              diff -r ${layout.legacyPackages.${system}.fleet.exports.laptop} ${./tests/layout-export/laptop} && touch $out
            '';

          # Every setting `fleet set` offers, with every value it offers (tests/settings.sh).
          settings =
            pkgs.runCommand "settings"
              {
                nativeBuildInputs = [
                  guide.fleetConfig
                ]
                ++ (with pkgs; [
                  jq
                  gawk
                  diffutils
                ]);
                FLEET_SETTINGS = guide.settings;
              }
              ''
                export HOME=$TMPDIR/home && mkdir -p $HOME/.ssh && echo "ssh-ed25519 AAAAfile test" >$HOME/.ssh/test.pub
                ${seedTailcat "$HOME/.cache"}
                cp -r ${./template} repo && chmod -R u+w repo && cd repo
                bash ${./tests/settings.sh} && touch $out
              '';
          # The journeys, run as you run them, in a repo made from the template (tests/journeys.sh).
          journeys =
            let
              setSecret = pkgs.callPackage ./lib/set-secret.nix { };
              nix = pkgs.writeShellApplication {
                name = "nix";
                runtimeInputs = [
                  setSecret
                  pkgs.jq
                  pkgs.coreutils
                ];
                text = builtins.readFile ./tests/nix.sh;
              };
            in
            pkgs.runCommand "journeys"
              {
                nativeBuildInputs = [
                  (import ./lib/guide.nix { inherit pkgs nix; })
                  nix
                ]
                ++ (with pkgs; [
                  openssh
                  jq
                  age
                  sops
                  diffutils
                  (python3.withPackages (p: [ p.pyte ]))
                  git
                ]);
                FLEET_TEMPLATE = ./template;
                FLEET_EXPECTED = ./tests/journeys/expected;
                FLEET_SEED_TAILCAT = pkgs.writeShellScript "seed-tailcat" (seedTailcat "$1");
                FLEET_TERMINAL_TEST = ./tests/terminal.py;
              }
              ''
                export HOME=$TMPDIR/home && mkdir -p $HOME
                bash ${./tests/journeys.sh} && touch $out
              '';
          # The repo the journeys leave evaluates to a full system (with tests/fleet's hardware).
          journeys-result =
            drv "journeys-result"
              (mkFleet {
                root = ./tests/journeys/expected;
                modules = [ { sops.validateSopsFiles = false; } ];
              }).nixosConfigurations.pc.config.system.build.toplevel;
        };

      # Before a release (needs KVM, a few minutes): `nix build .#boot-test`. The example
      # fleet's machine, with all its modules, boots: its people exist, SSH answers, and
      # its admin may use sudo. Not in `checks`, which stay offline and fast.
      legacyPackages.${system}.boot-test =
        let
          fleet = example.legacyPackages.${system}.fleet.nixos;
        in
        pkgs.testers.runNixOSTest {
          name = "fleet-boot";
          node.specialArgs = fleet.specialArgs;
          node.pkgsReadOnly = false;
          nodes.pc = {
            imports = fleet.modules.pc;
            virtualisation.memorySize = 4096;
          };
          testScript = ''
            pc.wait_for_unit("multi-user.target")
            pc.succeed("id admin && id user")
            pc.wait_for_unit("sshd.service")
            pc.wait_for_open_port(22)
            pc.succeed("sudo -l -U admin | grep -q ALL")
            pc.succeed("test \"$(cat /etc/hostname)\" = pc")
          '';
        };

      # For working on the template itself.
      devShells.${system}.default = example.devShells.${system}.default;

      formatter.${system} = pkgs.nixfmt;
    };
}
