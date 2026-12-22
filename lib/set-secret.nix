# set-secret (scripts/set-secret.sh), with sops's config: the fleet's (mkFleet), or none, where
# the caller sets SOPS_CONFIG itself (the journey tests).
{
  lib,
  writeShellApplication,
  mkpasswd,
  sops,
  gawk,
  coreutils,
  git,
  agePlugins ? [ ],
  sopsConfigFile ? null,
}:
writeShellApplication {
  name = "set-secret";
  runtimeEnv = lib.optionalAttrs (sopsConfigFile != null) { SOPS_CONFIG = sopsConfigFile; };
  runtimeInputs = [
    mkpasswd
    sops
    gawk
    coreutils
    git
  ]
  ++ agePlugins;
  text = builtins.readFile ../scripts/set-secret.sh;
}
