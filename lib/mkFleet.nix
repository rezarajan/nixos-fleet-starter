# Builds a whole fleet from a private repo's data. A private repo's flake.nix is just:
#
#   outputs = { fleet, ... }: fleet.lib.mkFleet {
#     site = import ./site.nix;
#     hosts = import ./hosts.nix;
#     hostsDir = ./hosts;
#     secretsFile = ./secrets/common.yaml;
#   };
#
# The machines are the names in `hosts` (each value is a NixOS module with that machine's
# settings), plus any directory under `hostsDir` with a default.nix. `hostsDir/<name>/` also
# holds what `fleet` records about a machine: facter.json (its hardware) and install.json
# (facts fixed at install time, like system.stateVersion).
{ inputs }:
{
  site,
  hosts ? { },
  hostsDir,
  secretsFile,
  # Extra modules given to every machine.
  modules ? [ ],
  system ? "x86_64-linux",
}:
let
  inherit (inputs) nixpkgs disko sops-nix colmena;
  lib = nixpkgs.lib;
  # legacyPackages, not `import nixpkgs {}`: keeps the flake's version info (26.11.<date>),
  # the same as nixosConfigurations use.
  pkgs = nixpkgs.legacyPackages.${system};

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

  # Passed to every module as `fleet`, next to `site`.
  fleet = { inherit secretsFile; };
  specialArgs = { inherit site fleet; };

  modulesFor = name: modulesFor' name true;
  modulesFor' =
    name: withFacts:
    [
      disko.nixosModules.disko
      sops-nix.nixosModules.sops
      ../modules
      (
        { lib, ... }:
        {
          networking.hostName = name;
          # The fleet's Tailcat client, recorded with the machine's identity.
          access.tailcat.fleetClient = lib.mkIf (hasHostFile name "identity.json") (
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
          facts = if hasHostFile name "install.json" then lib.importJSON (hostFile name "install.json") else { };
        in
        {
          system.stateVersion = facts.stateVersion or (lib.mkDefault lib.trivial.release);
          machine.boot.loader = lib.mkIf (facts ? bootLoader) facts.bootLoader;
        }
      )
    ]
    ++ lib.optional (hasHostFile name "default.nix") (hostsDir + "/${name}")
    ++ lib.optional (hosts ? ${name}) hosts.${name}
    ++ modules;

  nixosConfigurations = lib.genAttrs hostNames (
    name:
    lib.nixosSystem {
      inherit system specialArgs;
      modules = modulesFor name;
    }
  );

  # Machines with no remote access path are operated in person; Colmena cannot reach them.
  remoteHosts = lib.filter (name: nixosConfigurations.${name}.config.access.remote) hostNames;

  # One kexec installer for the whole fleet. It carries each machine's identity across
  # kexec at run time, so it holds nothing machine-specific (see installer/).
  installerSystem = lib.nixosSystem {
    inherit system specialArgs;
    modules = [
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
  installerImage = pkgs.callPackage ../installer/image.nix { inherit installerBoot; };

  # The `fleet` command: each machine's programs, built from its configuration (lib/fleet/).
  fleetCommand = import ./fleet {
    inherit pkgs lib system nixosConfigurations hostNames hasHostFile admins installer installerImage;
    inherit sopsConfigFile agePlugins;
    # Each machine as a fresh install would see it (without its recorded install facts):
    # a reinstall gets the configured boot loader, not the one recorded last time.
    freshConfigs = lib.genAttrs hostNames (
      name: (lib.nixosSystem { inherit system specialArgs; modules = modulesFor' name false; }).config
    );
  };
  fleetCli = fleetCommand.dispatcher;

  admins = site.secrets.admins or [ ];
  # Bring your own key: the age plugins your key needs (`age-plugin-<name>`), wherever sops runs.
  agePlugins = map (
    n: pkgs."age-plugin-${n}" or (throw "secrets.agePlugins: nixpkgs has no age-plugin-${n}")
  ) (site.secrets.agePlugins or [ ]);
  identityOf = name: lib.importJSON (hostFile name "identity.json");
  hostRecipients = map (name: { inherit name; inherit (identityOf name) age; }) (
    lib.filter (name: hasHostFile name "identity.json") hostNames
  );
  sopsConfig = lib.concatStringsSep "\n" (
    [
      "# From site.nix (secrets.admins) and hosts/*/identity.json, by mkFleet. sops reads it via SOPS_CONFIG."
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

  # sops's config, as a store path: tools get it through the standard SOPS_CONFIG variable,
  # so nothing writes a .sops.yaml into the repo.
  sopsConfigFile = pkgs.writeText "sops.yaml" sopsConfig;

  setSecret = pkgs.writeShellApplication {
    name = "set-secret";
    runtimeEnv.SOPS_CONFIG = sopsConfigFile;
    runtimeInputs = [ pkgs.mkpasswd pkgs.sops pkgs.gawk pkgs.coreutils ] ++ agePlugins;
    text = builtins.readFile ../scripts/set-secret.sh;
  };
in
{
  inherit nixosConfigurations;

  # What the `fleet` command needs to know about the fleet as a whole.
  fleetMeta = {
    hosts = hostNames;
    # Age public keys of the people who may decrypt everything, including the fleet seed.
    sopsAdmins = admins;
    # sops's config: the admins decrypt everything; each machine also decrypts the common
    # secrets, with its identity (hosts/<name>/identity.json, recorded by `fleet`). Read after
    # recording a new identity, to re-encrypt the secrets to it.
    sopsConfig = sopsConfig;
    # Machines whose identity has not been recorded yet.
    missingIdentities = lib.filter (name: !(hasHostFile name "identity.json")) hostNames;
  };

  # `colmena apply` uses this. Same nixpkgs and module list as above, so both build the same
  # system; only the built-in NixOS manual differs (it lists Colmena's deployment.* options).
  colmenaHive = colmena.lib.makeHive (
    {
      meta = {
        nixpkgs = pkgs;
        inherit specialArgs;
      };
      defaults.deployment = {
        targetUser = site.deployUser;
        buildOnTarget = false; # build on your machine; the workstations only receive the result
        allowLocalDeployment = false;
      };
    }
    // lib.genAttrs remoteHosts (name: {
      imports = modulesFor name;
      # The host name is its Tailscale MagicDNS name, so this works from anywhere.
      deployment.targetHost = name;
      deployment.tags = [ "workstations" ];
    })
  );

  # `nix run .#fleet.hosts.<host>.install` and friends; `fleet` dispatches to these.
  legacyPackages.${system}.fleet = {
    inherit (fleetCommand) hosts sync steps;
  };

  packages.${system} = {
    inherit installer installerBoot installerImage;
    fleet = fleetCli;
    set-secret = setSecret;
  };

  apps.${system}.fleet = {
    type = "app";
    program = "${fleetCli}/bin/fleet";
  };

  # `nix develop` gives you every tool the README uses.
  devShells.${system}.default = pkgs.mkShell {
    # Standard sops variables: the config comes from Nix; your key is yours to name
    # (SOPS_AGE_KEY_FILE), so nothing here assumes where it lives.
    SOPS_CONFIG = sopsConfigFile;
    packages = [
      colmena.packages.${system}.colmena
      fleetCli
      setSecret
      pkgs.nixos-anywhere
      pkgs.nixos-facter
      pkgs.sops
      pkgs.age
      pkgs.ssh-to-age
      pkgs.mkpasswd
      pkgs.tailcat
    ] ++ agePlugins;
  };
}
