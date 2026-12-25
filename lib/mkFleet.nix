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
#   secrets/common.yaml       the secrets every machine shares, encrypted with sops
#   secrets/hosts/<name>.yaml a machine's own secrets, which only it (and the admins) can decrypt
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

  # A tag's settings, checked by themselves (a machine applies them in lib/machine.nix).
  tagSettings =
    tag:
    let
      f =
        (lib.evalModules {
          modules = [
            ../modules/options.nix
            (nixpkgs + "/nixos/modules/misc/assertions.nix")
            siteModule
            {
              _file = "${toString root}/site.json (tagged.${tag})";
              fleet = lib.mkOverride 900 site.tagged.${tag};
            }
          ];
        }).config.fleet;
    in
    # What the hardware report decides needs a machine.
    removeAttrs f [ "disk" ]
    // {
      disk = removeAttrs f.disk [ "bootMode" ];
    };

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
      n:
      !(lib.elem n [
        "managed"
        "local"
      ])
      && builtins.pathExists (hostsDir + "/${n}/default.nix")
    ) (subdirs hostsDir)
  );
  ofKind =
    kind:
    map
      (name: {
        inherit name kind;
        rel = "hosts/${kind}/${name}";
      })
      (
        lib.filter (n: builtins.pathExists (hostsDir + "/${kind}/${n}/host.json")) (
          subdirs (hostsDir + "/${kind}")
        )
      );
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
          settings =
            if m.kind == "legacy" then legacy.${m.name} or { } else lib.importJSON (dir + "/host.json");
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
    assert lib.assertMsg (
      twice == [ ]
    ) "a machine is in two places (hosts/managed, hosts/local, hosts.json): ${toString twice}";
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
  stored = import ./stored.nix { inherit lib; };
  # secretsIn OWN NAME: the secrets a machine declares in its own file, or in the common one.
  secretsIn =
    own: name:
    lib.attrNames (
      lib.filterAttrs (
        n: s:
        !lib.hasPrefix "tailcat-key-" n
        &&
          # Without a common file yet, a secret that names no file has none.
          ((builtins.tryEval (toString s.sopsFile)).value == toString (hostSecretsOf name)) == own
      ) configurations.${name}.config.sops.secrets
    );
  hostSecretsOf = name: root + "/secrets/hosts/${name}.yaml"; # it may not exist yet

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
      hostSecrets = hostSecretsOf name;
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

  # Machines with no remote access path are operated in person; nothing deploys them. `fleet
  # deploy` sends the sealed ones their system (they are a Colmena hive too), and the others
  # their part of /etc/nixos.
  sealed = name: configurations.${name}.config.fleet.sealed;
  deployable = lib.filter (
    name: info.${name}.kind != "local" && configurations.${name}.config.fleet.access.remote
  ) readyNames;
  remoteHosts = lib.filter sealed deployable;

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
      assert lib.assertMsg (
        rootInputs ? fleet
      ) "flake.nix: the fleet template must be the input named fleet";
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

  # Whether any machine may be on the tailnet, from the settings files alone (evaluating every
  # machine for this would slow down each install): a fleet with none needs no auth key.
  usesTailscale =
    let
      on = s: s.access.tailscale.enable or false;
    in
    site.access.tailscale.enable
    || lib.any on (lib.attrValues site.tagged)
    || lib.any (i: on i.settings) (lib.attrValues info);

  # One kexec installer for the whole fleet, for each architecture.
  # It carries each machine's identity across kexec at run time, so it holds nothing
  # machine-specific (see installer/).
  targets = [
    "x86_64-linux"
    "aarch64-linux"
  ];
  installerSystem = lib.genAttrs targets (
    target:
    lib.nixosSystem {
      system = target;
      inherit specialArgs;
      modules = [
        ../modules/options.nix
        siteModule # the fleet's Wi-Fi networks
        inputs.nixos-images.nixosModules.kexec-installer
        inputs.nixos-images.nixosModules.noninteractive
        inputs.sops-nix.nixosModules.sops
        ../installer
        (if builtins.pathExists (root + "/installer.nix") then root + "/installer.nix" else { }) # the fleet's own additions
        {
          _module.args = {
            kexecRunSrc = inputs.nixos-images + "/nix/kexec-installer/kexec-run.sh";
            inherit usesTailscale;
            storedAuthKey = stored secretsFile "tailscale-auth-key";
          };
        }
      ];
    }
  );
  # Reached by kexec from a running system...
  installerFor = lib.mapAttrs (_: i: i.config.system.build.kexecInstallerTarball) installerSystem;
  # ...or booted from a USB stick (`fleet image`): the very same kernel and initrd.
  installerBootFor = lib.mapAttrs (_: i: i.config.system.build.fleetBoot) installerSystem;

  admins = site.secrets.admins;
  identityOf = name: lib.importJSON (hostFile name "identity.json");
  hostRecipients = map (name: {
    inherit name;
    inherit (identityOf name) age;
  }) (lib.filter (name: hasHostFile name "identity.json") hostNames);
  ageLine = r: "          - ${r}";
  sopsConfig = lib.concatStringsSep "\n" (
    [
      "# From site.json (secrets.admins) and hosts/*/identity.json, by mkFleet. sops reads it via SOPS_CONFIG."
      "creation_rules:"
      "  # The fleet seed, and what issues Tailscale keys: admins only. Machines never get them."
      "  - path_regex: secrets/(fleet|admin)\\.yaml$"
      "    key_groups:"
      "      - age:"
    ]
    ++ map ageLine admins
    # A machine's own secrets: admins and that machine.
    ++ lib.concatMap (
      name:
      [
        "  - path_regex: secrets/hosts/${name}\\.yaml$"
        "    key_groups:"
        "      - age:"
      ]
      ++ map ageLine (admins ++ map (h: h.age) (lib.filter (h: h.name == name) hostRecipients))
    ) hostNames
    ++ [
      "  # Everything else: admins and every machine."
      "  - path_regex: secrets/[^/]+\\.yaml$"
      "    key_groups:"
      "      - age:"
    ]
    ++ map ageLine admins
    ++ map (h: ageLine "${h.age} # ${h.name}") hostRecipients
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
      imageFor = lib.mapAttrs (
        target: installerBoot:
        pkgs.callPackage ../installer/image.nix {
          inherit installerBoot;
          targetPkgs = nixpkgs.legacyPackages.${target};
        }
      ) installerBootFor;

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
            + copy (root + "/secrets/hosts/${name}.yaml") "fleet/secrets.yaml"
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
          installerFor
          imageFor
          systemOf
          ;
        pkgsFor = target: nixpkgs.legacyPackages.${target};
        inherit sopsConfigFile agePlugins exports;
        machines = lib.mapAttrs (name: i: {
          inherit (i) kind rel;
          sealed = sealed name;
        }) info;
        inherit isReady identityOf;
        nixosConfigurations = configurations;
        # Each machine as a fresh install would see it (without its recorded install facts):
        # a reinstall gets the configured boot loader, not the one recorded last time.
        freshConfigs = lib.genAttrs hostNames (name: (configFor name (systemOf name) false).config);
      };

      setSecret = pkgs.callPackage ./set-secret.nix { inherit agePlugins sopsConfigFile; };

      # The journeys, and after them the fleet's own (journeys.txt in its repo).
      journeys =
        let
          own = root + "/journeys.txt";
        in
        if builtins.pathExists own then
          pkgs.writeText "journeys.txt" (
            builtins.readFile ../scripts/journeys.txt + "\n" + builtins.readFile own
          )
        else
          ../scripts/journeys.txt;

      fleetGuide = import ./guide.nix {
        inherit pkgs journeys;
        tools = [
          fleetCommand.dispatcher
          setSecret
          colmena.packages.${system}.colmena
        ]
        ++ agePlugins;
      };

      # `fleet`: guided with no command, or a journey without a host (`fleet install`,
      # `fleet add host=x`); otherwise the command above. `fleet status` and, without a
      # terminal (CI), `fleet deploy` mean every machine, so they need no guiding.
      fleetCli = pkgs.writeShellApplication {
        name = "fleet";
        runtimeInputs = [ pkgs.gnugrep ];
        text = ''
          guided() {
            [ $# -gt 0 ] || return 0
            grep -q "^## $1 " ${journeys} || return 1
            case "$1 ''${2:-}" in
              "status ") return 1 ;;
              "deploy ") [ -t 0 ] && [ -t 2 ] ;;
              "$1 " | *" --yes" | *" --fresh" | *" -h" | *" --help" | *=*) return 0 ;;
              *) return 1 ;;
            esac
          }
          if guided "$@"; then exec ${fleetGuide}/bin/fleet-guide "$@"; fi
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
            # The tags' settings too, those of a tag no machine has yet included.
            builtins.deepSeq (map tagSettings (lib.attrNames site.tagged)) (pkgs.writeText "settings" "ok")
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
          installer = installerFor.${system};
          installerBoot = installerBootFor.${system};
          installerImage = imageFor.${system};
          fleet = fleetCli;
          set-secret = setSecret;
        };
      # `nix run .#fleet.hosts.<host>.install` and friends; `fleet` dispatches to these.
      # sopsConfig: who decrypts what, read again by `fleet sync` after it records an identity.
      legacyPackages.fleet = {
        inherit (fleetCommand)
          hosts
          sync
          deploy
          status
          steps
          stepsFor
          ;
        # The system the repo builds for each installed machine: what `fleet status` compares.
        systems = lib.genAttrs readyNames (
          name: configurations.${name}.config.system.build.toplevel.outPath
        );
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
            inherit (f) sealed tags;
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
        # The secrets the machines declare, by name (fleet writes the tailcat-key-* ones itself):
        # those in the common file, and what issues the Tailscale keys if some machine has none
        # stored (secrets/admin.yaml)...
        secrets = lib.sort lib.lessThan (
          lib.unique (
            lib.optional (lib.any (
              name:
              configurations.${name}.config.fleet.access.tailscale.enable
              && !(stored secretsFile "tailscale-auth-key" || stored (hostSecretsOf name) "tailscale-auth-key")
            ) hostNames) "tailscale-oauth-secret"
            ++ lib.concatMap (secretsIn false) hostNames
          )
        );
        # ...and each machine's own (secrets/hosts/<name>.yaml).
        ownSecrets = lib.filterAttrs (_: l: l != [ ]) (lib.genAttrs hostNames (secretsIn true));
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
      deployment.targetHost =
        let
          a = nixosConfigurations.${name}.config.fleet.access.address;
        in
        if a == null then name else a;
      deployment.targetUser = nixosConfigurations.${name}.config.fleet.deployUser;
      deployment.tags = [ "workstations" ] ++ nixosConfigurations.${name}.config.fleet.tags;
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
