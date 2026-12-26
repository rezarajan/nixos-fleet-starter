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
      armTest =
        host:
        import ./tests/arm.nix {
          pkgs = nixpkgs.legacyPackages.${host};
          arm = nixpkgs.legacyPackages.aarch64-linux;
          fleet = servers;
        };
      servers = mkFleet {
        root = ./tests/servers;
        modules = [ { sops.validateSopsFiles = false; } ];
      };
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
      packages = lib.genAttrs [ system "aarch64-linux" ] (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          guide = import ./lib/guide.nix { inherit pkgs; };
        in
        {
          inherit guide;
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
        }
      );
      apps = lib.genAttrs [ system "aarch64-linux" ] (system: {
        default = {
          type = "app";
          program = "${self.packages.${system}.default}/bin/fleet";
        };
      });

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
          # The factory (installer/): what makes two images the same one, and what is in the catalogue.
          factory =
            let
              f = import ./installer {
                inherit nixpkgs;
                ownExtensions = ./tests/install/extensions;
              };
              of = extensions: { inherit system extensions; };
              both = f.compose (of [
                "tools"
                "bcachefs"
              ]);
              names = map (l: l.name) both.layers;
              file = i: name: (lib.findFirst (l: l.name == name) null i.layers).file.drvPath;
            in
            assert f.extensions ? tools && f.extensions ? wifi;
            assert
              names == [
                "base"
                "bcachefs"
                "tools"
                "custom"
              ];
            assert
              (f.schematic (of [
                "bcachefs"
                "tools"
                "tools"
              ])).id == both.schematic.id;
            assert (f.schematic (of [ "tools" ])).id != both.schematic.id;
            # A layer is built once, whatever it is combined with.
            assert file both "tools" == file (f.compose (of [ "tools" ])) "tools";
            assert file both "base" == file (f.compose (of [ ])) "base";
            assert !(builtins.tryEval (f.compose (of [ "nope" ])).boot.drvPath).success;
            pkgs.writeText "factory" "ok";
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
          # `nix fmt` has nothing to change.
          format = pkgs.runCommand "format" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
            find ${./.} -name '*.nix' -exec nixfmt --check {} + && touch $out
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
              same = a: b: a.config.system.build.toplevel.drvPath == b.config.system.build.toplevel.drvPath;
              onMachine =
                (self.lib.mkMachine { root = ./tests/layout-export/laptop; }).nixosConfigurations.laptop;
            in
            assert same onMachine layout.nixosConfigurations.laptop;
            pkgs.runCommand "export" { nativeBuildInputs = [ pkgs.diffutils ]; } ''
              diff -r ${
                layout.legacyPackages.${system}.fleet.exports.laptop
              } ${./tests/layout-export/laptop} && touch $out
            '';

          # Servers (tests/servers): a fleet with no Tailscale and no desktop, whose machines share
          # settings by tag, one of them with a disk layout of its own and a secret of its own.
          servers =
            let
              f = servers;
              of = name: f.nixosConfigurations.${name}.config;
              web = of "web-1";
              db = of "db-1";
              edge = of "edge-1";
              fleet = f.legacyPackages.${system}.fleet;
              undone = mkFleet {
                root = ./tests/servers;
                modules = [
                  (
                    { config, hostSecretsFile, ... }:
                    {
                      sops.validateSopsFiles = false;
                      sops.secrets = lib.mkIf (config.networking.hostName == "web-1") {
                        tls-key.sopsFile = hostSecretsFile;
                      };
                    }
                  )
                ];
              };
              names = map lib.getName web.environment.systemPackages;
            in
            # A tag's settings win over site.json's, and the machine's own over its tags'.
            assert web.fleet.sealed && web.fleet.disk.encrypt && !db.fleet.disk.encrypt;
            assert db.fleet.disk.layout == "custom" && web.fleet.disk.layout == "standard";
            # No graphical session, and none of what comes with one.
            assert !web.services.desktopManager.plasma6.enable && !web.services.pipewire.enable;
            assert !web.services.avahi.enable && !web.programs.obs-studio.enable;
            assert !(lib.elem "google-chrome" names) && !(lib.elem "pdfcraft" names);
            # A mirrored /boot with a loader that does not install there is refused before the install.
            assert lib.any (a: !a.assertion && lib.hasInfix "/boot is on a mirror" a.message)
              (servers.nixosConfigurations.db-1.extendModules {
                modules = [ { fleet.boot.loader = lib.mkForce "systemd-boot"; } ];
              }).config.assertions;
            assert lib.all (a: a.assertion || !lib.hasInfix "mirror" a.message) db.assertions;
            # The disks are the machine's own, and what goes with the standard layout is off.
            assert
              lib.attrNames db.disko.devices.disk == [
                "a"
                "b"
              ]
              && db.boot.swraid.enable;
            assert db.fileSystems."/".fsType == "ext4" && db.services.snapper.configs == { };
            # Its own secret comes from its own file, and `fleet secret` does not ask for it.
            assert
              toString db.sops.secrets.db-password.sopsFile == toString ./tests/servers/secrets/hosts/db-1.yaml;
            # What it does ask for: the means to issue edge-1's Tailscale key, as none is stored.
            assert fleet.secrets == [ "tailscale-oauth-secret" ];
            assert
              fleet.ownSecrets == {
                db-1 = [ "db-password" ];
              };
            # A secret declared before it is stored: `fleet secret` asks for it, and the build says so.
            assert
              undone.legacyPackages.${system}.fleet.ownSecrets.web-1 == [ "tls-key" ]
              && lib.any (
                a: !a.assertion && lib.hasInfix "--host web-1 value tls-key" a.message
              ) undone.nixosConfigurations.web-1.config.assertions;
            # The repo's own installer.nix and journeys.txt are taken in.
            assert lib.hasInfix "fleet-test-installer" f.packages.${system}.installerBoot.buildCommand;
            assert lib.hasInfix "age1hostdb-1" fleet.sopsConfig;
            # An ARM machine, desktop included, all the way to its installer and its USB image.
            assert edge.nixpkgs.hostPlatform.system == "aarch64-linux" && edge.boot.loader.limine.enable;
            assert edge.services.desktopManager.plasma6.enable;
            assert !(edge.sops.secrets ? tailscale-auth-key);
            assert lib.all (p: builtins.isString p.drvPath) [
              edge.system.build.toplevel
              fleet.hosts.edge-1.install
              fleet.hosts.edge-1.finish
              fleet.hosts.edge-1.image
              fleet.hosts.edge-1.deploy
              f.packages.aarch64-linux.installer
            ];
            # Where it is, and so its tags, are Colmena's too.
            assert f.colmenaHive.nodes.web-1.config.deployment.targetHost == "203.0.113.10";
            assert lib.elem "database" f.colmenaHive.nodes.db-1.config.deployment.tags;
            pkgs.linkFarm "servers" (
              f.checks.${system}
              // {
                installer = drv "installer" f.packages.${system}.installer;
                journey = pkgs.runCommand "journey" { nativeBuildInputs = [ f.packages.${system}.fleet ]; } ''
                  export HOME=$PWD && cp -r ${./tests/servers} repo && chmod -R u+w repo && cd repo
                  fleet drain host=web-1 --yes | tee log && grep -q "draining web-1" log && touch $out
                '';
                disko = drv "disko" db.system.build.diskoScript;
                install = drv "install" fleet.hosts.db-1.install;
                finish = drv "finish" fleet.hosts.db-1.finish;
              }
            );
          # `fleet deploy`: which machines it picks, the canary, what a failure stops, and its exit
          # status (tests/rollout.sh), with programs that stand in for the machines'.
          rollout =
            let
              m = name: state: tags: {
                inherit name state tags;
                user = "admin";
              };
              deploy = pkgs.callPackage ./lib/fleet/deploy.nix {
                inherit system;
                # As if this computer cannot build for $CANNOT_BUILD (lib/fleet/default.nix).
                canBuild = ''canBuild() { [ "$1" != "''${CANNOT_BUILD:-}" ] || { echo "cannot build for $1" >&2; return 1; }; }'';
                selectHosts = import ./lib/fleet/select.nix {
                  inherit lib;
                  table = [
                    (m "db" "sealed" [ "db" ])
                    (m "kiosk" "no:it is a local machine: once installed it is on its own" [ "web" ])
                    (m "pc" "open" [ ])
                    (m "web-1" "sealed" [ "web" ])
                    (m "web-2" "sealed" [ "web" ])
                    (m "web-3" "sealed" [ "web" ])
                  ];
                };
                # nix build --out-link LINK REF...: a program for each machine, linked as Nix does.
                nix = pkgs.writeShellScriptBin "nix" ''
                  link=$3; shift 3
                  for ref; do
                    h=''${ref#*.hosts.\"}; h=''${h%%\"*}
                    how=$(sed -n "s/^$h //p" "$OUTCOMES")
                    [ "$how" != unbuildable ] || exit 1
                    mkdir -p "$link-$h/bin"
                    printf '#!%s\necho %s >>"$RAN"\nexit %s\n' ${pkgs.runtimeShell} "$h" "''${how:-0}" >"$link-$h/bin/fleet-deploy-$h"
                    chmod +x "$link-$h/bin/fleet-deploy-$h"
                  done
                '';
              };
            in
            pkgs.runCommand "rollout" { nativeBuildInputs = [ deploy ]; } ''
              bash ${./tests/rollout.sh} && touch $out
            '';
          # How a machine gets its Tailscale key: issued, or stored (tests/authkey.sh).
          authkey =
            pkgs.runCommand "authkey"
              {
                nativeBuildInputs = [
                  (pkgs.callPackage ./lib/fleet/authkey.nix { agePlugins = [ ]; })
                ]
                ++ (with pkgs; [
                  age
                  jq
                  python3Minimal
                  sops
                ]);
                FAKE_API = ./tests/authkey-api.py;
              }
              ''
                bash ${./tests/authkey.sh} && touch $out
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
      legacyPackages.aarch64-linux.arm-test = armTest "aarch64-linux";
      legacyPackages.${system} = {
        # What goes on an ARM machine, built, and its installer booted, emulated.
        arm-test = armTest system;
        boot-test =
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

        # A machine with a disk layout of its own (tests/servers' db-1, two mirrored disks): its
        # disks partitioned, the system installed on them, and booted from them.
        install-test =
          (servers.nixosConfigurations.db-1.extendModules {
            modules = [
              {
                disko.tests.extraConfig.sops.secrets = lib.mkForce { }; # placeholders: nothing to decrypt
                disko.tests.extraChecks = ''
                  machine.wait_for_unit("multi-user.target")
                  machine.succeed("test $(cat /etc/hostname) = db-1")
                  machine.succeed("findmnt -no SOURCE,FSTYPE / | grep -E '^/dev/md.* ext4'")
                  machine.succeed("findmnt -no SOURCE,FSTYPE /boot | grep -E '^/dev/md.* vfat'")
                  machine.succeed("test $(grep -c 'UU' /proc/mdstat) = 2") # both mirrors whole
                  machine.wait_for_unit("sshd.service")
                  machine.succeed("systemctl is-active postgresql.service")
                  # A disk dies (both its partition tables and its /boot are gone) and the power goes:
                  # the other one boots alone, with everything on it.
                  machine.succeed("echo kept >/root/kept && sync")
                  disk = "/dev/" + machine.succeed("lsblk -rno PKNAME $(readlink -f /dev/disk/by-partlabel/disk-a-boot)").split()[0]
                  size = int(machine.succeed(f"blockdev --getsz {disk}")) // 2048
                  machine.succeed(f"dd if=/dev/zero of={disk} bs=1M count=1100 conv=fsync")
                  machine.succeed(f"dd if=/dev/zero of={disk} bs=1M seek={size - 2} conv=fsync || true")
                  machine.crash()
                  machine.start()
                  machine.wait_for_unit("multi-user.target")
                  machine.succeed("grep -x kept /root/kept")
                  machine.succeed("test $(grep -cE '\\[(U_|_U)\\]' /proc/mdstat) = 2") # both mirrors, on one disk
                  machine.succeed("systemctl is-active postgresql.service")
                '';
              }
            ];
          }).config.system.build.installTest;

        # `fleet image` and `fleet install`, whole: a machine started from its image, with the
        # laptop's connection cut halfway.
        image-test =
          let
            fleet = mkFleet { root = ./tests/install; };
          in
          import ./tests/install-vm.nix {
            inherit pkgs fleet;
            host = fleet.legacyPackages.${system}.fleet;
          };

        # A machine joins a tailnet with a key issued for it, and comes back after it was removed.
        tailscale-test = import ./tests/tailscale-vm.nix {
          inherit pkgs;
          inherit (inputs) sops-nix;
        };

        # A deploy between two VMs, and a machine that undoes a bad one by itself.
        deploy-test = import ./tests/deploy-vm.nix {
          inherit pkgs;
          steps = lib.attrValues example.legacyPackages.${system}.fleet.steps;
        };
      };

      # For working on the template itself.
      devShells.${system}.default = example.devShells.${system}.default;

      formatter = lib.genAttrs [ system "aarch64-linux" ] (s: nixpkgs.legacyPackages.${s}.nixfmt);
    };
}
