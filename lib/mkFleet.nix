# `lib.mkFleet`: the whole fleet, from a fleet repo. Its flake.nix is
#
#   outputs = { fleet, ... }: fleet.lib.mkFleet { root = ./.; };
#
# and the file names are decided here, never there:
#
#   site.json            fleet-wide settings: fleet.* (modules/options.nix), as every machine's defaults
#   hosts.json           the machines: name -> its own fleet.* settings
#   hosts/<name>/        what `fleet` records about a machine (facter.json, install.json,
#                        identity.json), and optionally a default.nix (a NixOS module; a
#                        directory with one is a machine by itself)
#   secrets/common.yaml  the secrets, encrypted with sops
{ inputs }:
{
  root,
  # Extra NixOS modules for every machine.
  modules ? [ ],
  # The CPU architectures `nix flake show` lists every machine for, and `fleet` runs on. A
  # machine whose entry in hosts.json says `"system": "aarch64-linux"` is listed only for that one.
  systems ? [
    "x86_64-linux"
    "aarch64-linux"
  ],
}:
let
  inherit (inputs)
    nixpkgs
    disko
    sops-nix
    colmena
    ;
  lib = nixpkgs.lib;
  hostsDir = root + "/hosts";
  secretsFile = root + "/secrets/common.yaml";
  hosts = lib.importJSON (root + "/hosts.json");

  # site.json: defaults for every machine (a machine's hosts.json entry wins).
  siteModule = {
    _file = root + "/site.json"; # so a warning or error names the file
    fleet = lib.mkDefault (lib.importJSON (root + "/site.json"));
  };
  # The fleet-wide settings, without any machine: for what is not a machine's (sops, Colmena).
  site =
    (lib.evalModules {
      modules = [
        ../modules/options.nix
        (nixpkgs + "/nixos/modules/misc/assertions.nix") # where renamed settings warn
        siteModule
      ];
    }).config.fleet;

  dirHosts =
    if builtins.pathExists hostsDir then
      builtins.attrNames (
        lib.filterAttrs (
          name: type: type == "directory" && builtins.pathExists (hostsDir + "/${name}/default.nix")
        ) (builtins.readDir hostsDir)
      )
    else
      [ ];
  hostNames = lib.unique (builtins.attrNames hosts ++ dirHosts);

  hostFile = name: file: hostsDir + "/${name}/${file}";
  hasHostFile = name: file: builtins.pathExists (hostFile name file);

  # A machine is ready once its hardware is recorded (hosts/<name>/facter.json, by `fleet
  # install`, or by you before `fleet adopt`): only then can it be built. Until then it has
  # its `fleet` commands, but no system: it is left out of nixosConfigurations, packages and
  # the Colmena hive, so `nix flake check` and `colmena apply` work while it waits.
  isReady = name: hasHostFile name "facter.json";
  readyNames = lib.filter isReady hostNames;

  # A machine's architecture: what hosts.json declares, else what its hardware report says.
  declared =
    name:
    hosts.${name}.system
      or (if isReady name then (lib.importJSON (hostFile name "facter.json")).system or null else null);
  systemOf = name: if declared name != null then declared name else lib.head systems;
  systemsOf = name: if declared name != null then [ (declared name) ] else systems;

  specialArgs = { inherit secretsFile; };

  modulesFor = name: modulesFor' name true;
  modulesFor' =
    name: withFacts:
    [
      disko.nixosModules.disko
      sops-nix.nixosModules.sops
      ../modules
      siteModule
      {
        _file = root + "/hosts.json";
        fleet = hosts.${name} or { };
      }
      (
        { lib, ... }:
        {
          networking.hostName = name;
          # The fleet's Tailcat client, recorded with the machine's identity.
          fleet.access.tailcat.fleetClient = lib.mkIf (hasHostFile name "identity.json") (
            (lib.importJSON (hostFile name "identity.json")).tailcatClient or null
          );
          # Recorded by `fleet install` from the machine itself.
          hardware.facter.reportPath = lib.mkIf (hasHostFile name "facter.json") (
            lib.mkDefault (hostFile name "facter.json")
          );
        }
      )
    ]
    ++ lib.optionals withFacts [
      # Facts fixed at install time (install.json, written by `fleet install`): the NixOS
      # release it was installed with, and the bootloader its disk layout was made for. A
      # machine not installed yet gets the current release and the fleet's default loader.
      (
        { lib, ... }:
        let
          facts =
            if hasHostFile name "install.json" then lib.importJSON (hostFile name "install.json") else { };
        in
        {
          system.stateVersion = facts.stateVersion or (lib.mkDefault lib.trivial.release);
          fleet.boot.loader = lib.mkIf (facts ? bootLoader) (lib.mkForce facts.bootLoader);
        }
      )
    ]
    ++ lib.optional (hasHostFile name "default.nix") (hostsDir + "/${name}")
    ++ modules;

  configFor =
    name: system: withFacts:
    lib.nixosSystem {
      inherit system specialArgs;
      modules = modulesFor' name withFacts ++ [
        # The architecture before the hardware report says it (the report wins once there is
        # one): `fleet install` needs it for a machine that has none yet.
        { nixpkgs.hostPlatform = lib.mkOverride 1500 system; }
      ];
    };
  # Every machine, ready or not: for its `fleet` commands and the settings check.
  configurations = lib.genAttrs hostNames (name: configFor name (systemOf name) true);
  nixosConfigurations = lib.genAttrs readyNames (name: configurations.${name});

  # Machines with no remote access path are operated in person; Colmena cannot reach them.
  remoteHosts = lib.filter (name: configurations.${name}.config.fleet.access.remote) readyNames;

  # One kexec installer for the whole fleet (x86_64: kexec and the USB image's boot files are).
  # It carries each machine's identity across kexec at run time, so it holds nothing
  # machine-specific (see installer/).
  installerSystem = lib.nixosSystem {
    system = "x86_64-linux";
    inherit specialArgs;
    modules = [
      ../modules/options.nix
      siteModule # the fleet's Wi-Fi networks
      inputs.nixos-images.nixosModules.kexec-installer
      inputs.nixos-images.nixosModules.noninteractive
      sops-nix.nixosModules.sops
      ../installer
      { _module.args.kexecRunSrc = inputs.nixos-images + "/nix/kexec-installer/kexec-run.sh"; }
    ];
  };
  # Reached by kexec from a running system...
  installer = installerSystem.config.system.build.kexecInstallerTarball;
  # ...or booted from a USB stick (`fleet image`): the very same kernel and initrd.
  installerBoot = installerSystem.config.system.build.fleetBoot;

  admins = site.secrets.admins;
  identityOf = name: lib.importJSON (hostFile name "identity.json");
  hostRecipients = map (name: {
    inherit name;
    inherit (identityOf name) age;
  }) (lib.filter (name: hasHostFile name "identity.json") hostNames);
  sopsConfig = lib.concatStringsSep "\n" (
    [
      "# From site.json (secrets.admins) and hosts/*/identity.json, by mkFleet. sops reads it via SOPS_CONFIG."
      "creation_rules:"
      "  # The fleet seed: admins only. Machines never get it."
      "  - path_regex: secrets/fleet\\.yaml$"
      "    key_groups:"
      "      - age:"
    ]
    ++ map (a: "          - ${a}") admins
    ++ [
      "  # Everything else: admins and every machine."
      "  - path_regex: secrets/[^/]+\\.yaml$"
      "    key_groups:"
      "      - age:"
    ]
    ++ map (a: "          - ${a}") admins
    ++ map (h: "          - ${h.age} # ${h.name}") hostRecipients
    ++ [ "" ]
  );

  # Everything that runs on the machine you type `fleet` on, for each architecture it may be.
  # Machines are the same for all of them: `nix flake show` lists each one's system, for every
  # architecture it may have, as a derivation that is only evaluated, never built or fetched.
  forSystem =
    system:
    let
      # legacyPackages, not `import nixpkgs {}`: keeps the flake's version info (26.11.<date>),
      # the same as nixosConfigurations use.
      pkgs = nixpkgs.legacyPackages.${system};
      installerImage = pkgs.callPackage ../installer/image.nix { inherit installerBoot; };

      # Bring your own key: the age plugins your key needs (`age-plugin-<name>`), wherever sops runs.
      agePlugins = map (
        n: pkgs."age-plugin-${n}" or (throw "secrets.agePlugins: nixpkgs has no age-plugin-${n}")
      ) site.secrets.agePlugins;

      # sops's config, as a store path: tools get it through the standard SOPS_CONFIG variable,
      # so nothing writes a .sops.yaml into the repo.
      sopsConfigFile = pkgs.writeText "sops.yaml" sopsConfig;

      # The `fleet` command: each machine's programs, built from its configuration (lib/fleet/).
      fleetCommand = import ./fleet {
        inherit
          pkgs
          lib
          system
          hostNames
          hasHostFile
          admins
          installer
          installerImage
          ;
        inherit sopsConfigFile agePlugins;
        nixosConfigurations = configurations;
        # Each machine as a fresh install would see it (without its recorded install facts):
        # a reinstall gets the configured boot loader, not the one recorded last time.
        freshConfigs = lib.genAttrs hostNames (name: (configFor name (systemOf name) false).config);
      };

      setSecret = pkgs.callPackage ./set-secret.nix { inherit agePlugins sopsConfigFile; };

      fleetGuide = import ./guide.nix {
        inherit pkgs;
        tools = [
          fleetCommand.dispatcher
          setSecret
          colmena.packages.${system}.colmena
        ]
        ++ agePlugins;
      };

      # `fleet`: guided with no command, or a journey without a host (`fleet install`,
      # `fleet add host=x`); otherwise the command above, exactly as before.
      fleetCli = pkgs.writeShellApplication {
        name = "fleet";
        runtimeInputs = [ pkgs.gnugrep ];
        text = ''
          if [ $# -eq 0 ] || { grep -q "^## $1 " ${../scripts/journeys.txt} && case "''${2:-}" in "" | -* | *=*) true ;; *) false ;; esac; }; then
            exec ${fleetGuide}/bin/fleet-guide "$@"
          fi
          exec ${fleetCommand.dispatcher}/bin/fleet "$@"
        '';
      };

      # Each ready machine's system, for each architecture it may have (its own, once known).
      machines = lib.listToAttrs (
        map (name: {
          inherit name;
          value = if system == systemOf name then configurations.${name} else configFor name system true;
        }) (lib.filter (name: lib.elem system (systemsOf name)) readyNames)
      );

      # `nix flake check`, the test of an update (`nix flake update`, then this): every ready
      # machine evaluates to a full system (nothing is built), and every machine's settings
      # are real settings with valid values. A renamed setting warns here, naming the new one.
      evalOnly = name: drv: pkgs.writeText name (builtins.unsafeDiscardOutputDependency drv.drvPath);
      checks =
        lib.mapAttrs' (
          name: m: lib.nameValuePair "host-${name}" (evalOnly "host-${name}" m.config.system.build.toplevel)
        ) (lib.filterAttrs (name: _: system == systemOf name) machines)
        // {
          settings = builtins.deepSeq (lib.mapAttrs (_: c: c.config.fleet) configurations) (
            pkgs.writeText "settings" "ok"
          );
        };
    in
    {
      inherit checks;
      packages =
        assert lib.assertMsg (lib.all (
          n:
          !(builtins.elem n [
            "fleet"
            "set-secret"
            "installer"
            "installerBoot"
            "installerImage"
          ])
        ) hostNames) "a machine cannot be named fleet, set-secret or installer*: they are packages too";
        lib.mapAttrs (_: m: m.config.system.build.toplevel) machines
        // {
          inherit installer installerBoot installerImage;
          fleet = fleetCli;
          set-secret = setSecret;
        };
      # `nix run .#fleet.hosts.<host>.install` and friends; `fleet` dispatches to these.
      # sopsConfig: who decrypts what, read again by `fleet sync` after it records an identity.
      legacyPackages.fleet = {
        inherit (fleetCommand) hosts sync steps;
        inherit sopsConfig;
        # Each machine's NixOS modules and their arguments, as nixosConfigurations uses them:
        # for a NixOS test of a machine (the template's boot test).
        nixos = {
          inherit specialArgs;
          modules = lib.genAttrs hostNames modulesFor;
        };
        # What the guided fleet shows of each machine, from its evaluated settings: how far it
        # is (hardware recorded, installed), its disk and boot loader, and how it is reached.
        facts = lib.mapAttrs (
          name: c:
          let
            f = c.config.fleet;
          in
          {
            system = systemOf name;
            ready = isReady name;
            installed = hasHostFile name "install.json";
            adopted = !f.disk.manage;
            encrypt = f.disk.manage && f.disk.encrypt;
            loader = f.boot.loader;
            deployUser = f.deployUser;
            tailscale = f.access.tailscale.enable;
            ssh = f.access.ssh.enable;
            lan = f.access.ssh.enable && f.access.ssh.lan;
            tailcat = f.access.tailcat.provisioning || f.access.tailcat.fallback;
            fallback = f.access.tailcat.fallback;
          }
        ) configurations;
        # The secrets the machines need (fleet writes the tailcat-key-* ones itself).
        secrets = lib.sort lib.lessThan (
          lib.filter (n: !lib.hasPrefix "tailcat-key-" n) (
            lib.unique (lib.concatMap (c: lib.attrNames c.config.sops.secrets) (lib.attrValues configurations))
          )
        );
      };
      # `nix run .#fleet`, or just `nix run` in the fleet repo.
      apps = rec {
        fleet = {
          type = "app";
          program = "${fleetCli}/bin/fleet";
        };
        default = fleet;
      };
      # `nix develop` gives you every tool the README uses.
      devShell = pkgs.mkShell {
        # Standard sops variables: the config comes from Nix; your key is yours to name
        # (SOPS_AGE_KEY_FILE), so nothing here assumes where it lives.
        SOPS_CONFIG = sopsConfigFile;
        packages = [
          colmena.packages.${system}.colmena
          fleetCli
          setSecret
          pkgs.nixos-anywhere
          pkgs.nixos-rebuild # deploy one machine without Colmena: nixos-rebuild switch --target-host
          pkgs.nixos-facter
          pkgs.sops
          pkgs.age
          pkgs.ssh-to-age
          pkgs.mkpasswd
          pkgs.tailcat
        ]
        ++ agePlugins;
      };
    };
  each = f: lib.genAttrs systems (system: f (forSystem system));
in
{
  inherit nixosConfigurations;

  # `colmena apply` uses this. Same nixpkgs and module list as above, so both build the same
  # system; only the built-in NixOS manual differs (it lists Colmena's deployment.* options).
  colmenaHive = colmena.lib.makeHive (
    {
      meta = {
        nixpkgs = nixpkgs.legacyPackages.${lib.head systems};
        nodeNixpkgs = lib.genAttrs remoteHosts (name: nixpkgs.legacyPackages.${systemOf name});
        inherit specialArgs;
      };
      defaults.deployment = {
        buildOnTarget = false; # build on your machine; the workstations only receive the result
        allowLocalDeployment = false;
      };
    }
    // lib.genAttrs remoteHosts (name: {
      imports = modulesFor name;
      # The host name is its Tailscale MagicDNS name, so this works from anywhere.
      deployment.targetHost = name;
      deployment.targetUser = nixosConfigurations.${name}.config.fleet.deployUser;
      deployment.tags = [ "workstations" ];
    })
  );

  packages = each (x: x.packages);
  checks = each (x: x.checks);
  legacyPackages = each (x: x.legacyPackages);
  apps = each (x: x.apps);
  devShells = each (x: {
    default = x.devShell;
  });
}
