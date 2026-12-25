# fleet deploy's rollout (lib/fleet/deploy.nix) and which machines it picks (select.nix), offline:
# `nix build` is a stand-in that makes one program per machine, which ends as $OUTCOMES says and
# writes its name in $RAN. Run by the `rollout` check (flake.nix). The machines (in the check):
#   web-1 web-2 web-3 (sealed, tag web), db (sealed, tag db), pc (open), kiosk (local, tag web)
set -euo pipefail
export RAN=$PWD/ran OUTCOMES=$PWD/outcomes FLEET_FLAKE=$PWD SOPS_AGE_KEY=x XDG_RUNTIME_DIR=$PWD
fail() { echo "FAIL: $*" >&2; cat log >&2; exit 1; }
# deploy STATUS RAN -- ARGS: run it, and compare its exit status and the machines it reached.
deploy() {
  local want=$1 machines=$2 rc=0
  shift 3
  : >"$RAN"
  fleet-deploy "$@" >log 2>&1 || rc=$?
  [ "$rc" = "$want" ] || fail "fleet deploy $*: exit $rc, not $want"
  [ "$(sort "$RAN" | tr '\n' ' ')" = "${machines:+$machines }" ] || fail "fleet deploy $*: reached $(tr '\n' ' ' <"$RAN"), not $machines"
}
says() { grep -qF -- "$1" log || fail "it does not say: $1"; }

echo >"$OUTCOMES"
deploy 0 "db pc web-1 web-2 web-3" --
says "5 of 5 up to date"
deploy 0 "web-1 web-2 web-3" -- @web
says "kiosk: skipped, it is a local machine"
deploy 0 "db web-1 web-2 web-3" -- @sealed
deploy 0 "pc" -- @open
deploy 0 "db web-1" -- web-1,db web-1
deploy 0 "" -- --dry-run
CANNOT_BUILD=db deploy 1 "" --
says "cannot build for db"
deploy 2 "" -- @nothing
says "no machine has the tag nothing"
deploy 2 "" -- web-9
says "no machine 'web-9'"
deploy 1 "" -- kiosk
says "on its own"
deploy 2 "" -- --parallel none
deploy 2 "" -- --canary
deploy 2 "" -- @web --canary db
deploy 2 "" -- @web --via ssh:10.0.0.1
deploy 0 "web-1" -- web-1 --via ssh:10.0.0.1 --rollback=30

# One that fails, or is off, does not stop the others; which of the two decides the exit status.
echo "web-1 1" >"$OUTCOMES"
deploy 1 "db pc web-1 web-2 web-3" -- --parallel 1
says "failed: web-1"
echo "web-1 75" >"$OUTCOMES"
deploy 0 "db pc web-1 web-2 web-3" --
says "no answer (deploy again when they are on): web-1"
deploy 1 "web-1" -- web-1
deploy 1 "db web-1" -- db,web-1
echo "web-1 4" >"$OUTCOMES"
deploy 1 "db pc web-1 web-2 web-3" --
says "some units failed: web-1"

# A canary that does not come out well stops the rollout, whatever the reason.
for how in 1 4 75; do
  echo "web-2 $how" >"$OUTCOMES"
  deploy 1 "web-2" -- @web --canary web-2
  says "not touched: web-1 web-3"
done
echo >"$OUTCOMES"
deploy 0 "db pc web-1 web-2 web-3" -- --canary @db

# What does not build changes no machine, even in a later batch.
echo "web-3 unbuildable" >"$OUTCOMES"
deploy 1 "" -- --batch 2
says "no machine was changed"

# CI has no age key: the sealed machines need none, and an open one says what to do.
echo >"$OUTCOMES"
unset SOPS_AGE_KEY
export HOME=$PWD XDG_CONFIG_HOME=$PWD
deploy 0 "db web-1 web-2 web-3" -- @sealed
deploy 1 "" --
says "fleet deploy @sealed"
echo "rollout: all as expected"
