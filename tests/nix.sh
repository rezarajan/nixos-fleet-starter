# `nix` in the journey tests (tests/journeys.sh): only what the journeys it runs need, without
# Nix. `nix flake new -t REF DIR` copies the template; `nix run .#set-secret -- ARGS` runs
# set-secret with the sops config mkFleet makes from site.json (no machine has an identity here).
case "${1:-} ${2:-}" in
  "flake new") dir=${!#} && cp -r "$FLEET_TEMPLATE" "$dir" && chmod -R u+w "$dir" ;;
  "run .#set-secret")
    shift 3
    cfg=$FLEET_WS/tmp/sops.yaml
    jq -r '"creation_rules:", "  - path_regex: secrets/[^/]+\\.yaml$", "    key_groups:", "      - age:",
      (.secrets.admins[] | "          - " + .)' site.json >"$cfg"
    SOPS_CONFIG=$cfg exec set-secret "$@" ;;
  *) echo "nix (journey tests): not available here: nix $*" >&2; exit 1 ;;
esac
