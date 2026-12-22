# Guided `fleet [<journey>] [name=value ...] [--yes] [--fresh]`: answer, check the summary, run.
# Journeys are data (journeys.txt); answers and progress live in the git-ignored workspace, so
# runs resume. Steps run in bubblewrap, with a clean environment and Nix-store programs only.
# A journey with a `! once` line forgets its answers when it is done, so the next run asks again.
export PATH=$FLEET_GUIDE_PATH J=$FLEET_GUIDE_JOURNEYS
die() { gum log --level error "$*"; exit 1; }
d=$PWD
while [ "$d" != / ] && [ ! -f "$d/site.json" ]; do d=$(dirname "$d"); done
if [ -f "$d/site.json" ]; then ROOT=$d WS=$d/.fleet-guide; else ROOT=$PWD WS=${XDG_STATE_HOME:-$HOME/.local/state}/fleet-guide; fi
A=$WS/answers && mkdir -p "$WS/xdg" "$WS/run" "$WS/tmp" && echo '*' >"$WS/.gitignore" && touch "$A"
# One line when the fleet template upstream has moved on from the commit flake.lock pins.
if [ -t 1 ] && [ -f "$ROOT/flake.lock" ]; then
  read -r url ref rev < <(jq -r '.nodes[.nodes.root.inputs.fleet // empty] // empty | select(.locked.type == "github" and .original.rev == null)
    | "https://github.com/\(.locked.owner)/\(.locked.repo) \(.original.ref // "HEAD") \(.locked.rev)"' "$ROOT/flake.lock") || true
  new=$(GIT_TERMINAL_PROMPT=0 timeout 5 git ls-remote "${url:-}" "${ref:-}" 2>/dev/null | cut -f1 | head -1) || true
  [ -z "$new" ] || [ "$new" = "${rev:-}" ] || gum log --level info "The fleet template has changes upstream: fleet update"
fi
journey="" yes="" fresh="" sets=()
for a in "$@"; do case $a in --yes) yes=1 ;; --fresh) fresh=1 ;; *=*) sets+=("$a") ;; *) journey=$a ;; esac; done
[ -n "$journey" ] || journey=$(grep '^## ' "$J" | cut -c4- | gum filter --header "What do you want to do? (type to search)" --height 20 | cut -d' ' -f1)
[ -n "$journey" ] || exit 0
body=$(awk -v j="$journey" '/^## /{on=($2==j); next} on && NF && !/^#/' "$J")
[ -n "$body" ] || die "no journey '$journey'"
mapfile -t steps < <(grep -v '^[?!] ' <<<"$body")
mapfile -t asks < <(grep '^? ' <<<"$body")
once=$(grep -c '^! once' <<<"$body" || true)
P=$WS/$journey.$(cksum <<<"$body" | cut -d' ' -f1).done # progress belongs to this exact journey
[ -z "$fresh" ] || rm -f "$P"
get() { sed -n "s/^$1=//p" "$A" | tail -1; }
put() { { grep -v "^$1=" "$A" || true; printf '%s=%s\n' "$1" "$2"; } >"$A.new"; mv "$A.new" "$A"; }
progress() { cat "$P" 2>/dev/null || echo 0; }
title() { local t=${1%% | *} n v; while IFS='=' read -r n v; do t=${t//\$$n/$v}; done <"$A"; echo "$t"; }
for s in "${sets[@]}"; do grep -qxF -- "$s" "$A" || { put "${s%%=*}" "${s#*=}"; rm -f "$P"; }; done

# sandbox LINE: only Nix-store programs, a clean environment; read-only except the repo, the
# workspace (where tools keep their state) and the folders of your keys (to make new ones).
sandbox() {
  local e=(--clearenv --setenv HOME "$HOME" --setenv TERM xterm-256color --setenv LANG "${LANG:-C.UTF-8}"
    --setenv TMPDIR "$WS/tmp" --setenv XDG_RUNTIME_DIR "$WS/run" --setenv FLEET_WS "$WS"
    --setenv NIX_CONFIG "experimental-features = nix-command flakes") x n v
  local key=${SOPS_AGE_KEY_FILE:-$(get key)}
  for x in config cache state data; do e+=(--setenv "XDG_${x^^}_HOME" "$WS/xdg/$x"); done
  for x in PATH "${!FLEET_@}" SSH_AUTH_SOCK; do [ -z "${!x:-}" ] || e+=(--setenv "$x" "${!x}"); done
  while IFS='=' read -r n v; do [ -z "$n" ] || e+=(--setenv "$n" "$v"); done <"$A"
  [ -z "$key" ] || e+=(--setenv SOPS_AGE_KEY_FILE "$key")
  for x in "$key" "$(get sshkey)"; do [ -z "$x" ] || { x=$(dirname "$x"); mkdir -p "$x"; e+=(--bind "$x" "$x"); }; done
  bwrap --ro-bind / / --dev /dev --proc /proc --bind "$ROOT" "$ROOT" --bind "$WS" "$WS" \
    --tmpfs "$WS/run" "${e[@]}" --die-with-parent --chdir "$ROOT" -- "$BASH" -c "$1"
}
# ask NAME QUESTION [choose A B ... | filter LINE]: a pick-list, a fuzzy list, or typed text.
# A line of a list that ends in … ("add…") is typed: the answer is the line, then what you type.
ask() {
  local o r
  case $3 in
    choose*) read -ra o <<<"${3#choose}"; gum choose --header "$2" "${o[@]}" ;;
    filter*)
      r=$(sandbox "${3#filter}" 2>&1 | gum filter --header "$2" --height 15 | sed "s/^ *//")
      case $r in *…) r="${r%…} $(gum input --header "$2" --width 0)" ;; *) ;; esac
      echo "$r" ;;
    *) gum input --header "$2" --value "$(get "$1")" --width 0 ;;
  esac
}
# forget_after NAME: the answers asked after NAME may depend on it, so they are asked again.
forget_after() {
  local q n seen=""
  for q in "${asks[@]}"; do
    IFS='|' read -r n _ <<<"${q#? }"; n=${n// /}
    if [ -n "$seen" ]; then { grep -v "^$n=" "$A" || true; } >"$A.new"; mv "$A.new" "$A"; fi
    [ "$n" != "$1" ] || seen=1
  done
}
declare -A Q K
while :; do # ask for what is missing, then show the summary until you choose Run
  shown=()
  for q in "${asks[@]}"; do
    IFS='|' read -r n t k <<<"${q#? }"; n=${n// /}; Q[$n]=${t# }; K[$n]=${k# }
    if ! grep -q "^$n=" "$A"; then [ -t 0 ] || die "$journey needs $n: give $n=..."; put "$n" "$(ask "$n" "${Q[$n]}" "${K[$n]}")"; fi
    shown+=("  $n = $(get "$n")")
  done
  [ -z "$yes" ] || break
  i=0 list=()
  for s in "${steps[@]}"; do i=$((i + 1)); m=" "; [ "$i" -gt "$(progress)" ] || m="✓"; list+=("  $m $i. $(title "$s")"); done
  gum style --border rounded --padding "0 1" "$journey" "" "Answers" "${shown[@]}" "" "Steps" "${list[@]}"
  case $(gum choose Run "Change an answer" "Start over" Quit) in
    Run) break ;;
    "Change an answer") n=$(printf '%s\n' "${shown[@]}" | gum choose | awk '{print $1}') &&
      put "$n" "$(ask "$n" "${Q[$n]}" "${K[$n]}")" && rm -f "$P" && forget_after "$n" ;;
    "Start over") rm -f "$P" ;;
    *) exit 0 ;;
  esac
done
i=0
for s in "${steps[@]}"; do
  i=$((i + 1)); [ "$i" -gt "$(progress)" ] || continue
  gum style --foreground 212 "▸ $(title "$s")"; s=${s#* | }; gum style --faint "  ${s:0:100}"
  if [[ $s == "sudo "* ]]; then # needs root: the system's sudo, with Nix-store programs
    for x in /run/wrappers/bin/sudo /usr/bin/sudo; do [ -x "$x" ] && break; done; mapfile -t av <"$A"
    "$x" env -i PATH="$PATH" FLEET_WS="$WS" "${av[@]}" "$BASH" -c "${s#sudo }"
  else sandbox "$s"; fi || die "step $i failed. Fix the cause, then run: fleet $journey"
  echo "$i" >"$P"
done
rm -f "$P"
if [ "$once" -gt 0 ]; then
  for q in "${asks[@]}"; do IFS='|' read -r n _ <<<"${q#? }"; { grep -v "^${n// /}=" "$A" || true; } >"$A.new"; mv "$A.new" "$A"; done
fi
gum style --foreground 212 "Done: $journey"
