#!/bin/sh
# platform: host-agnostic -- runs the tree's bin/recaulk-config with 10.9's own /bin/sh and readlink (RECAULK_TEST_PHASE)
# spec: README.md "How to use" -- the installed bin/recaulk-config, reached through a symlink as the mavergreen helper
#       links it, names the tree it sits in, prints one line of version, and every path its flags name exists.
#       tests/recaulk-config.sh links and runs with the flags, on the host that built the tree; this half is what the
#       10.9 guest can check of the pkg it installed, which has no compiler
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
runtime_half
fail=0
bad() { echo "FAIL: $*"; fail=1; }
d="$(mktemp -d "${TMPDIR:-/tmp}/recaulk-config-tree.XXXXXX")"
trap 'rm -rf "$d"' EXIT
mkdir "$d/bin"
ln -s "$T/bin/recaulk-config" "$d/bin/recaulk-config"
P="$(cd -P "$T" && pwd -P)"
got="$(PATH="$d/bin:$PATH" recaulk-config --prefix)" || bad "recaulk-config --prefix exited non-zero"
[ "$got" = "$P" ] || bad "recaulk-config --prefix printed '$got', not the tree's '$P'"
v="$("$d/bin/recaulk-config" --version)" || bad "recaulk-config --version exited non-zero"
[ -n "$v" ] && [ "$v" = "$(cat "$T/share/recaulk/version")" ] || bad "recaulk-config --version printed '$v'"
for opt in --cflags --libs --dylib-libs; do
  flags="$("$d/bin/recaulk-config" "$opt")" || { bad "recaulk-config $opt exited non-zero"; continue; }
  # spec: README.md "How to use" -- the flags are shell words for eval; each path one names is in the tree
  eval "set -- $flags"
  for w in "$@"; do
    case "$w" in -L*) p="${w#-L}" ;; /*) p="$w" ;; *) continue ;; esac
    [ -e "$p" ] || bad "recaulk-config $opt names $p, which is not in the tree"
    case "$p" in "$P"/*) ;; *) bad "recaulk-config $opt names $p, outside the tree $P" ;; esac
  done
done
[ "$fail" = 0 ] && echo "recaulk-config-tree OK ($v)"
exit $fail
