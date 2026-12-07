#!/bin/sh
# platform: host-agnostic -- POSIX sh, 10.9's /bin/sh (bash 3.2) included; installed as bin/recaulk-config
#   usage: recaulk-config --prefix | --cflags | --libs | --dylib-libs | --version
#          Prints, on one line, what to build with the Recaulk tree this script sits in, wherever that tree is:
#          --prefix its absolute path (symlinks resolved), as it is; the flag options shell words, with a word holding
#          anything but a path's usual characters single-quoted, for eval; --version the tree's
#          share/recaulk/version. Anything else prints this usage on stderr and exits 2.
# spec: README.md "How to use" -- the flags are the ones the README gives, relative to the tree
set -eu
usage() {
  echo 'usage: recaulk-config --prefix | --cflags | --libs | --dylib-libs | --version' >&2
  exit 2
}
[ $# = 1 ] || usage
case "$1" in --prefix|--cflags|--libs|--dylib-libs|--version) ;; *) usage ;; esac

# platform: a CDPATH would make cd print its directory, and choose another one
unset CDPATH
# platform: $0 names this script as it was started; with no slash, it was run as sh recaulk-config from its own
#           directory (a program found on PATH gets the path the search found)
self="$0"
case "$self" in */*) ;; *) self="./$self" ;; esac
# platform: 10.9's readlink has no -f, so each link is followed one at a time, a relative one from its own directory;
#           the mavergreen helper links a product's bin/ entries into the family's shared bin/ (not named here: a
#           script in the standalone archive names no install location, not even in a comment). Every cd is cd -P: a
#           plain cd takes dir/.. as text, which is wrong where dir is itself a link (a bin/ in a link farm)
hops=0
while [ -L "$self" ]; do
  hops=$((hops + 1))
  [ "$hops" -le 40 ] || { echo "recaulk-config: $0 is a loop of symbolic links" >&2; exit 1; }
  link="$(readlink "$self")"
  case "$link" in
    /*) self="$link" ;;
    *) self="$(cd -P "$(dirname "$self")" && pwd -P)/$link" \
         || { echo "recaulk-config: cannot follow $self" >&2; exit 1; } ;;
  esac
done
prefix="$(cd -P "$(dirname "$self")/.." && pwd -P)" || { echo "recaulk-config: cannot find the tree above $self" >&2; exit 1; }

# platform: q WORD prints WORD as one shell word: as it is when it holds only a path's usual characters, else
#           single-quoted, a ' inside written '\''
q() {
  case "$1" in
    *[!A-Za-z0-9_./,:=+@%-]*|'') printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" ;;
    *) printf '%s' "$1" ;;
  esac
}
case "$1" in
  --prefix) printf '%s\n' "$prefix" ;;
  --cflags) printf '%s\n' "-isystem $(q "$prefix/include/recaulk")" ;;
  # spec: README.md "How to use" -- 10.9's ld64-241 needs the frameworks and libraries a member names; lld adds them itself
  --libs) printf '%s\n' "$(q "$prefix/lib/librecaulk.a") -framework CoreFoundation -lobjc -lc++abi" ;;
  # spec: README.md "How to use" -- libRecaulkSystem.dylib is @rpath/libRecaulkSystem.dylib, found by this rpath
  # platform: the rpath goes through -Xlinker, one argument each: -Wl, splits its argument at every comma, a path's too
  --dylib-libs) printf '%s\n' "$(q "-L$prefix/lib") -lRecaulkSystem -Xlinker -rpath -Xlinker $(q "$prefix/lib")" ;;
  # spec: README.md "How to use" -- share/recaulk/version is one line, the version; anything else is not a file this
  #       tree's build wrote, and is refused rather than printed
  --version)
    vf="$prefix/share/recaulk/version"
    [ -f "$vf" ] || { echo "recaulk-config: $prefix has no share/recaulk/version" >&2; exit 1; }
    v="$(cat "$vf")"
    case "$v" in ''|*'
'*) echo "recaulk-config: $vf is not one line" >&2; exit 1 ;; esac
    printf '%s\n' "$v" ;;
esac
