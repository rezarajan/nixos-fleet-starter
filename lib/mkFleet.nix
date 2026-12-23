# `lib.mkFleet`: the whole fleet, from a fleet repo. Its flake.nix is
#
#   outputs = { fleet, ... }: fleet.lib.mkFleet { root = ./.; };
#
# and the file names are decided here, never there:
#
#   site.json                 fleet-wide settings: fleet.* (modules/options.nix), as every machine's defaults
#   hosts/managed/<name>/     a machine the fleet keeps configuring (sealed, or not: fleet.sealed)
#   hosts/local/<name>/       a machine installed once, then on its own
#     host.json               its own fleet.* settings
#     configuration.nix       its own NixOS module (and hardware-configuration.nix, and any file they import)
#     facter.json install.json identity.json   what `fleet` recorded about it
#   shared/default.nix        NixOS modules for every machine (optional)
#   secrets/common.yaml       the secrets, encrypted with sops
#
# The first layout is read too, unchanged: hosts.json (name -> its settings) and hosts/<name>/
# (what fleet recorded, and an optional default.nix). Its machines are managed and sealed.
{ inputs }:
{
  root,
  # Extra NixOS modules for every machine.
  modules ? [ ],
  # The CPU architectures `nix flake show` lists every machine for, and `fleet` runs on. A
  # machine whose settings say `"system": "aarch64-linux"` is listed only for that one.
  systems ? [
    "x86_64-linux"
    "aarch64-linux"
  ],
}:
let
  inherit (inputs) nixpkgs colmena;
  lib = nixpkgs.lib;
  machine = import ./machine.nix { inherit inputs; };
  hostsDir = root + "/hosts";
  secretsFile = root + "/secrets/common.yaml";
  opt = p: if builtins.pathExists p then p else null;

  # site.json: defaults for every machine (a machine's own settings win).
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

  # The machines: kind (managed, local, or legacy: the first layout), where its folder is
  # (rel: from the repo's root), its settings, and its NixOS module.
  subdirs =
    d:
    if builtins.pathExists d then
      builtins.attrNames (lib.filterAttrs (_: t: t == "directory") (builtins.readDir d))
    else
      [ ];
  legacyFile = root + "/hosts.json";
  legacy = if builtins.pathExists legacyFile then lib.importJSON legacyFile else { };
  legacyNames = lib.unique (
    builtins.attrNames legacy
    ++ lib.filter (
      n: !(lib.elem n [ "managed" "local" ]) && builtins.pathExists (hostsDir + "/${n}/default.nix")
    ) (subdirs hostsDir)
  );
  ofKind =
    kind:
    map (name: {
      inherit name kind;
      rel = "hosts/${kind}/${name}";
    }) (lib.filter (n: builtins.pathExists (hostsDir + "/${kind}/${n}/host.json")) (subdirs (hostsDir + "/${kind}")));
  found =
    map (name: {
      inherit name;
      kind = "legacy";
      rel = "hosts/${name}";
    }) legacyNames
    ++ ofKind "managed"
    ++ ofKind "local";
  info = lib.listToAttrs (
    map (
      m:
      let
        dir = root + "/${m.rel}";
      in
      lib.nameValuePair m.name (
        m
        // {
          inherit dir;
          settings = if m.kind == "legacy" then legacy.${m.name} or { } else lib.importJSON (dir + "/host.json");
          hostFile = if m.kind == "legacy" then legacyFile else dir + "/host.json";
          configuration =
            if m.kind == "legacy" then
              (if builtins.pathExists (dir + "/default.nix") then dir else null)
            else
              opt (dir + "/configuration.nix");
        }
      )
    ) found
  );
  hostNames =
    let
      all = map (m: m.name) found;
      twice = lib.filter (n: lib.count (x: x == n) all > 1) (lib.unique all);
    in
    assert lib.assertMsg (twice == [ ]) "a machine is in two places (hosts/managed, hosts/local, hosts.json): ${toString twice}";
    lib.attrNames info;

  hostFile = name: file: info.${name}.dir + "/${file}";
  hasHostFile = name: file: builtins.pathExists (hostFile name file);

  # A machine is ready once its hardware is recorded (hosts/<name>/facter.json, by `fleet
  # install`, or by you before `fleet adopt`): only then can it be built. Until then it has
  # its `fleet` commands, but no system: it is left out of nixosConfigurations, packages and
  # the Colmena hive, so `nix flake check` and `colmena apply` work while it waits.
  isReady = name: hasHostFile name "facter.json";
  readyNames = lib.filter isReady hostNames;

  # A machine's architecture: what its settings declare, else what its hardware report says.
  declared =
    name:
    info.${name}.settings.system
      or (if isReady name then (lib.importJSON (hostFile name "facter.json")).system or null else null);
  systemOf = name: if declared name != null then declared name else lib.head systems;
  systemsOf = name: if declared name != null then [ (declared name) ] else systems;

  specialArgs = { inherit secretsFile; };

  # A machine's modules: the very ones its /etc/nixos builds with (lib/machine.nix), then the
  # `modules` given to mkFleet (which /etc/nixos does not get: use shared/ for those).
  modulesFor = name: modulesFor' name true;
  modulesFor' =
    name: withFacts:
    let
      i = info.${name};
    in
    machine.modules {
      inherit name withFacts;
      inherit (i) kind hostFile configuration;
      site = root + "/site.json";
      host = i.settings;
      identity = opt (hostFile name "identity.json");
      install = opt (hostFile name "install.json");
      facter = opt (hostFile name "facter.json");
      shared = opt (root + "/shared");
    }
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

  # Machines with no remote access path are operated in person; nothing deploys them. Colmena
  # deploys the sealed ones; `fleet deploy` sends the others their part of /etc/nixos.
  sealed = name: configurations.${name}.config.fleet.sealed;
  deployable = lib.filter (
    name: info.${name}.kind != "local" && configurations.${name}.config.fleet.access.remote
  ) readyNames;
  remoteHosts = lib.filter sealed deployable;
  openHosts = lib.filter (name: !sealed name) deployable;

  # A machine's /etc/nixos: its flake (the fleet repo's inputs, as locked), the fleet's part
  # (fleet/), and its own files (everything else in its folder). lib/machine.nix builds it.
  lockFile = root + "/flake.lock";
  lock = if builtins.pathExists lockFile then lib.importJSON lockFile else null;
  flakeInputs =
    if lock == null then
      [ ''inputs.fleet.url = "github:rezarajan/nixos-fleet-starter";'' ]
    else
      let
        rootInputs = lock.nodes.${lock.root}.inputs;
        follows = l: ''"${lib.concatStringsSep "/" l}"'';
      in
      assert lib.assertMsg (rootInputs ? fleet) "flake.nix: the fleet template must be the input named fleet";
      lib.concatLists (
        lib.mapAttrsToList (
          n: ref:
          if lib.isList ref then
            [ "inputs.${n}.follows = ${follows ref};" ]
          else
            let
              node = lock.nodes.${ref};
            in
            [ ''inputs.${n}.url = "${builtins.flakeRefToString node.original}";'' ]
            ++ lib.optional (!(node.flake or true)) "inputs.${n}.flake = false;"
            ++ lib.mapAttrsToList (s: l: "inputs.${n}.inputs.${s}.follows = ${follows l};") (
              lib.filterAttrs (_: lib.isList) (node.inputs or { })
            )
        ) rootInputs
      );
  flakeNix = builtins.toFile "flake.nix" ''
    # This machine's flake: `sudo nixos-rebuild switch` builds it. Written by fleet, as are
    # flake.lock and fleet/; change configuration.nix and hardware-configuration.nix.
    {
      ${lib.concatStringsSep "\n  " flakeInputs}
      outputs = { fleet, ... }: fleet.lib.mkMachine { root = ./.; };
    }
  '';
  fleetReadme = builtins.toFile "README" ''
    The fleet's part of this machine: replaced whole by `fleet deploy`, so changes made here
    are lost. Change ../configuration.nix instead (an option set here is overridden there with
    lib.mkForce). machine.json says which machine this is; the rest is described in the
    fleet template's lib/machine.nix.
  '';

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
      inputs.sops-nix.nixosModules.sops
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

      # Each machine's /etc/nixos (lib/machine.nix), as `fleet install` and `fleet deploy`
      # send it. A machine of the first layout has none: `fleet migrate` moves it first.
      exports = lib.genAttrs hostNames (
        name:
        let
          i = info.${name};
          machineJson = builtins.toFile "machine.json" (
            builtins.toJSON {
              inherit name;
              inherit (i) kind;
              system = systemOf name;
            }
          );
          copy = from: to: lib.optionalString (builtins.pathExists from) "cp -r ${from} $out/${to}\n";
        in
        if i.kind == "legacy" then
          throw "${name} is described in hosts.json (the first layout): move it to hosts/managed first, with fleet migrate"
        else
          pkgs.runCommand "fleet-export-${name}" { } (
            ''
              cp -r ${i.dir} $out && chmod -R u+w $out
              rm -f $out/host.json $out/install.json $out/identity.json
              mkdir $out/fleet
              cp ${flakeNix} $out/flake.nix
              cp ${fleetReadme} $out/fleet/README
              cp ${machineJson} $out/fleet/machine.json
              cp ${i.dir + "/host.json"} $out/fleet/host.json
              cp ${root + "/site.json"} $out/fleet/site.json
            ''
            + copy lockFile "flake.lock"
            + copy (i.dir + "/install.json") "fleet/install.json"
            + copy (i.dir + "/identity.json") "fleet/identity.json"
            + copy secretsFile "fleet/common.yaml"
            + copy (root + "/shared") "fleet/shared"
          )
      );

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
        inherit sopsConfigFile agePlugins exports;
        colmena = colmena.packages.${system}.colmena;
        machines = lib.mapAttrs (name: i: {
          inherit (i) kind rel;
          sealed = sealed name;
        }) info;
        inherit remoteHosts openHosts;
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
        inherit sopsConfig exports;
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
            inherit (info.${name}) kind rel;
            sealed = f.sealed;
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

  # `colmena apply` uses this, for the sealed machines. Same nixpkgs and module list as above,
  # so both build the same system; only the built-in NixOS manual differs (it lists Colmena's
  # deployment.* options).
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
