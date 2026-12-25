# Which machines a command is about, in shell: `select_hosts <word>...` fills the array `picked`
# from names, @tags, @sealed, @open and @all (commas or spaces between them; none: @all), in the
# fleet's order, each once. A name that cannot be picked stops with the reason; a tag skips it.
#
# `table`: one line per machine, written by Nix: name, login, state and tags. state: sealed,
# open, or why it cannot be reached, after "no:".
{ lib, table }:
''
  table=${
    lib.escapeShellArg (
      lib.concatMapStringsSep "\n" (
        m:
        lib.concatStringsSep "|" [
          m.name
          m.user
          m.state
          (lib.concatMapStrings (t: ",${t}") m.tags + ",")
        ]
      ) table
    )
  }
  # row NAME: its line of the table, in name, user, state and tags.
  # shellcheck disable=SC2034 # not every command uses all four
  row() {
    while IFS='|' read -r name user state tags; do
      if [ "$name" = "$1" ]; then return 0; fi
    done <<<"$table"
    return 1
  }
  select_hosts() {
    local w found words=() want=" "
    IFS=$', \t\n' read -r -d "" -a words <<<"$*" || true
    [ "''${#words[@]}" -gt 0 ] || words=(@all)
    for w in "''${words[@]}"; do
      case $w in
        @*)
          found=no
          while IFS='|' read -r name _ state tags; do
            case $w,$state in
              @all,no:* | @sealed,no:* | @open,no:*) continue ;;
              @all,* | @sealed,sealed | @open,open) ;;
              *) case $tags in *",''${w#@},"*) ;; *) continue ;; esac ;;
            esac
            found=yes
            case $state in no:*) echo "    - $name: skipped, ''${state#no:}" >&2 ;; *) want+="$name " ;; esac
          done <<<"$table"
          case $found,$w in
            no,@all | no,@sealed | no,@open | yes,*) ;;
            *) echo "fleet: no machine has the tag ''${w#@}" >&2; exit 2 ;;
          esac ;;
        *)
          row "$w" || { echo "fleet: no machine '$w' in this fleet" >&2; exit 2; }
          case $state in no:*) echo "fleet: $w: ''${state#no:}" >&2; exit 1 ;; esac
          want+="$w " ;;
      esac
    done
    picked=()
    while IFS='|' read -r name _; do
      case $want in *" $name "*) picked+=("$name") ;; esac
    done <<<"$table"
  }
''
