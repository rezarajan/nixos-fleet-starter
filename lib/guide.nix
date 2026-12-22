# The guided side of `fleet` (scripts/fleet-guide.sh, scripts/journeys.txt). It and every step
# it runs use only the programs below and in `tools`, from the Nix store: FLEET_GUIDE_PATH
# replaces PATH. `tools` is what a fleet repo adds (its fleet, set-secret, colmena); `nix` is
# replaced only in the journey tests (tests/journeys.sh). `template` is what `new` starts from.
{
  pkgs,
  tools ? [ ],
  nix ? pkgs.nix,
  template ? "github:rezarajan/nixos-fleet-starter",
}:
let
  inherit (pkgs) lib;
  # Every setting `fleet set` offers, from modules/options.nix, one per line:
  #   <scopes> | <setting> | <kind> | <allowed values> | <what it does>
  # scopes: site (site.json), machine (hosts.json), user, wifi (an entry of users or wifi).
  # kind: bool, int, text, enum or list. @name: a list fleet-config makes at run time.
  settings =
    let
      lists = {
        timeZone = "@zones";
        locale = "@locales";
        keyboardLayout = "@layouts";
        deployUser = "@admins";
        "access.tailcat.region" = "@regions";
        "secrets.agePlugins" = "@plugins";
        sshKeys = "@sshkeys";
      };
      inner = t: if t.name == "nullOr" then inner t.nestedTypes.elemType else t;
      kind =
        t:
        if t.name == "bool" then
          "bool"
        else if t.name == "enum" then
          "enum"
        else if t.name == "listOf" then
          "list"
        else if lib.hasInfix "Int" t.name then
          "int"
        else
          "text";
      scopeOf =
        path:
        if lib.hasPrefix "secrets." path then
          "site"
        else if path == "system" then
          "machine"
        else
          "site,machine";
      rows =
        scope: prefix: set:
        lib.concatLists (
          lib.mapAttrsToList (
            n: o:
            let
              path = prefix + n;
              t = inner o.type;
            in
            if lib.hasPrefix "_" n || o.internal or false || o.readOnly or false then
              [ ]
            else if !lib.isOption o then
              rows scope "${path}." o
            # users and wifi: the settings of one entry (user, wifi)
            else if t.name == "attrsOf" then
              rows (lib.removeSuffix "s" n) "" (t.nestedTypes.elemType.getSubOptions [ ])
            else
              [
                (lib.concatStringsSep " | " [
                  (if scope != null then scope else scopeOf path)
                  path
                  (kind t)
                  (lists.${path} or (if t.name == "enum" then toString t.functor.payload.values else ""))
                  o.description
                ])
              ]
          ) set
        );
    in
    pkgs.writeText "fleet-settings" (
      lib.concatLines (
        rows null "" (lib.evalModules { modules = [ ../modules/options.nix ]; }).options.fleet
      )
    );

  # A journey's questions as one form you can go back through (lib/ask). Its tests, keypresses
  # included, run as it builds.
  fleetAsk = pkgs.buildGoModule {
    pname = "fleet-ask";
    version = "1";
    src = ./ask;
    vendorHash = "sha256-VPqw652e1Z6Apk9WsSdSTyCuSyXo5JsiMKo7xZHC0TM=";
  };

  # Reads and changes the fleet's settings (site.json, hosts.json): the guide's `set`, `add`, ...
  fleetConfig = pkgs.writeShellApplication {
    name = "fleet-config";
    excludeShellChecks = [ "SC2016" ]; # the jq programs are in single quotes on purpose
    runtimeInputs = with pkgs; [
      jq
      sops
      tailcat
      gawk
      gnugrep
      gnused
      coreutils
    ];
    runtimeEnv = {
      FLEET_SETTINGS = settings;
      FLEET_ZONES = "${pkgs.tzdata}/share/zoneinfo";
      FLEET_LOCALES = "${pkgs.glibc}/share/i18n/locales";
      FLEET_XKB = "${pkgs.xkeyboard_config}/share/X11/xkb/rules/base.lst";
      FLEET_AGE_PLUGINS = lib.concatStringsSep " " (
        map (lib.removePrefix "age-plugin-") (
          lib.filter (lib.hasPrefix "age-plugin-") (builtins.attrNames pkgs)
        )
      );
    };
    text = builtins.readFile ../scripts/fleet-config.sh;
  };
in
pkgs.writeShellApplication {
  name = "fleet-guide";
  runtimeEnv = {
    FLEET_GUIDE_JOURNEYS = ../scripts/journeys.txt;
    FLEET_GUIDE_PATH = lib.makeBinPath (
      with pkgs;
      [
        gum
        git
        jujutsu
        age
        openssh
        sops
        ssh-to-age
        tailcat
        jq
        util-linux
        coreutils
        gawk
        gnugrep
        gnused
        bashInteractive
      ]
      ++ [
        nix
        fleetAsk
        fleetConfig
      ]
      ++ tools
    );
    FLEET_ZONES = "${pkgs.tzdata}/share/zoneinfo"; # time zones, for `fleet setup`
    FLEET_TEMPLATE_REF = template;
  };
  text = builtins.readFile ../scripts/fleet-guide.sh;
  passthru = { inherit fleetConfig settings; };
}
