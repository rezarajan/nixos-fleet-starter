# One machine's NixOS modules, wherever it is built: in the fleet repo (mkFleet), or on the
# machine itself from its /etc/nixos (mkMachine). Both build through `modules`, with the same
# files in the same order, so both give the very same system (the `export` check holds them
# to it).
#
#   lib.mkMachine { root = ./.; }   the flake.nix of a machine's /etc/nixos (fleet export writes it):
#
#   /etc/nixos/
#     flake.nix  flake.lock        the fleet's: inputs are the fleet template, never your fleet repo
#     fleet/                       the fleet's part, replaced whole by `fleet deploy`:
#       machine.json               its name, kind and architecture
#       site.json  host.json       the fleet-wide settings, and its own
#       install.json identity.json what fleet recorded (release, boot loader; its public keys)
#       common.yaml                the secrets every machine shares, encrypted
#       secrets.yaml               its own secrets, encrypted to it alone (if it has any)
#       shared/                    the fleet repo's shared/ (NixOS modules for every machine)
#     configuration.nix            the machine's: yours to change
#     hardware-configuration.nix   the machine's: its hardware (./facter.json), and yours
#     facter.json                  the machine's: `fleet-hardware` records it again
{ inputs }:
let
  inherit (inputs) nixpkgs disko sops-nix;
  lib = nixpkgs.lib;
  opt = p: if builtins.pathExists p then p else null;

  # name, kind (managed, local, legacy), site: site.json, host: its settings (and hostFile,
  # where they are, for messages), identity, install, facter, shared, configuration,
  # hostSecrets: paths or null. withFacts = false: as a fresh install would see it (no install.json).
  modules =
    {
      name,
      kind,
      site,
      host,
      hostFile,
      identity ? null,
      install ? null,
      facter ? null,
      shared ? null,
      configuration ? null,
      hostSecrets ? null,
      withFacts ? true,
    }:
    [
      disko.nixosModules.disko
      sops-nix.nixosModules.sops
      ../modules
      # site.json: defaults for every machine (a machine's own settings win).
      {
        _file = site; # so a warning or error names the file
        fleet = lib.mkDefault (lib.importJSON site);
      }
    ]
    # Its tags' settings (site.json's tagged.<tag>): over site.json's, under its own. Two tags
    # that disagree on a setting are an error, which the machine settles by setting it itself.
    ++ map (tag: {
      _file = "${toString site} (tagged.${tag})";
      fleet = lib.mkOverride 900 ((lib.importJSON site).tagged.${tag} or { });
    }) (host.tags or [ ])
    ++ [
      {
        _file = hostFile;
        fleet = host;
      }
      (
        { lib, ... }:
        {
          networking.hostName = name;
          # Its own secrets file (it may not exist yet): sops.secrets.<name>.sopsFile = hostSecretsFile;
          _module.args.hostSecretsFile = hostSecrets;
          # The fleet's Tailcat client, recorded with the machine's identity.
          fleet.access.tailcat.fleetClient = lib.mkIf (identity != null) (
            (lib.importJSON identity).tailcatClient or null
          );
          # Recorded by `fleet install` from the machine itself.
          hardware.facter.reportPath = lib.mkIf (facter != null) (lib.mkDefault facter);
          # Local machines are on their own; machines of the old hosts.json stay sealed, as they
          # always were, unless they say otherwise (site.json's mkDefault wins over this).
          fleet.sealed =
            if kind == "local" then
              lib.mkForce false
            else
              lib.mkIf (kind == "legacy") (lib.mkOverride 1100 true);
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
          facts = if install != null then lib.importJSON install else { };
        in
        {
          system.stateVersion = facts.stateVersion or (lib.mkDefault lib.trivial.release);
          fleet.boot.loader = lib.mkIf (facts ? bootLoader) (lib.mkForce facts.bootLoader);
        }
      )
    ]
    ++ lib.optional (shared != null) shared
    ++ lib.optional (configuration != null) configuration;

  # A machine's /etc/nixos, as its flake.nix calls it.
  mkMachine =
    { root }:
    let
      f = root + "/fleet";
      m = lib.importJSON (f + "/machine.json");
    in
    {
      nixosConfigurations.${m.name} = lib.nixosSystem {
        inherit (m) system;
        specialArgs.secretsFile = f + "/common.yaml";
        modules =
          modules {
            inherit (m) name kind;
            site = f + "/site.json";
            host = lib.importJSON (f + "/host.json");
            hostFile = f + "/host.json";
            identity = opt (f + "/identity.json");
            install = opt (f + "/install.json");
            facter = opt (root + "/facter.json");
            shared = opt (f + "/shared");
            hostSecrets = f + "/secrets.yaml";
            configuration = opt (root + "/configuration.nix");
          }
          ++ [ { nixpkgs.hostPlatform = lib.mkOverride 1500 m.system; } ];
      };
    };
in
{
  inherit modules mkMachine;
}
