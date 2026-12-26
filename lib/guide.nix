# The guided side of `fleet` (lib/tui, scripts/journeys.txt). It and every step
# it runs use only the programs below and in `tools`, from the Nix store: FLEET_GUIDE_PATH
# replaces PATH. `tools` is what a fleet repo adds (its fleet, set-secret, colmena); `nix` is
# replaced only in the journey tests (tests/journeys.sh). `template` is what `new` starts from.
{
  pkgs,
  tools ? [ ],
  nix ? pkgs.nix,
  template ? "github:rezarajan/nixos-fleet-starter",
  journeys ? ../scripts/journeys.txt,
}:
let
  inherit (pkgs) lib;
  # Every setting `fleet set` offers, from modules/options.nix, one per line:
  #   <scopes> | <setting> | <kind> | <allowed values> | <what it does>
  # scopes: site (site.json), machine (its host.json), tag (site.json's tagged.<tag>), user,
  #   wifi (an entry of users or wifi).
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
        tags = "@tags";
        "installer.extensions" = "@extensions";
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
        else if
          lib.elem path [
            "system"
            "tags"
            "access.address"
          ]
        then
          "machine"
        else if path == "access.tailscale.clientId" then
          "site"
        else
          "site,machine,tag";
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

  # The app (Go: Bubble Tea, Lip Gloss, Bubbles, huh). Its tests, keypresses on the screens
  # included, run as it builds.
  app = pkgs.buildGoModule {
    pname = "fleet-tui";
    version = "1";
    src = ./tui;
    vendorHash = "sha256-jaUTL9v+lTR798XDNNBIZdz44A749Ze8N8GgIYgjz0E=";
    # Its tests also parse the journeys it ships with.
    preCheck = "export FLEET_GUIDE_JOURNEYS=${../scripts/journeys.txt}";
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
    FLEET_GUIDE_JOURNEYS = journeys;
    FLEET_GUIDE_PATH = lib.makeBinPath (
      with pkgs;
      [
        git
        jujutsu
        gnupg # jj and git sign commits with it when your configuration says so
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
        fleetConfig
      ]
      ++ tools
    );
    FLEET_TEMPLATE_REF = template;
  };
  text = ''exec ${app}/bin/fleet-tui "$@"'';
  passthru = { inherit app fleetConfig settings; };
}
