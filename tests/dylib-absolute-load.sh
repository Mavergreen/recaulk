#!/bin/sh
# platform: host-agnostic -- builds an x86_64 program on the staged dylib and rewrites its load path; runs it on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "How to use" -- libRecaulkSystem.dylib's install name is @rpath/libRecaulkSystem.dylib, and a binary
#       whose load command names the dylib's absolute path, as a Drydock recipe's does, still loads it from there
#       with no rpath and no DYLD_LIBRARY_PATH
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
fail() { echo "FAIL: $*"; exit 1; }
id=@rpath/libRecaulkSystem.dylib
pkg=/usr/local/mavergreen/recaulk/lib/libRecaulkSystem.dylib
if compiling; then
  # platform: the room install_name_tool needs to write a longer load path than the one the link wrote
  "$CC" $FLAGS -arch x86_64 -Wall -Werror tests/c/dylib_absolute_load.c -L"$T/lib" -lRecaulkSystem \
    -framework CoreFoundation -Wl,-headerpad_max_install_names -o "$(tbin rpath)"
  "$OTOOL" -l "$(tbin rpath)" | grep -q LC_RPATH && fail "the program carries an rpath"
  # spec: README.md "How to use" -- the program loads the dylib by the absolute path in the tree it runs against: the
  #       stage's, here and on a 10.9 machine running both halves, or the pkg's, on the guest
  for v in tree pkg; do
    if [ $v = tree ]; then to="$T/lib/libRecaulkSystem.dylib"; else to="$pkg"; fi
    cp "$(tbin rpath)" "$(tbin $v)"
    "$INSTALL_NAME_TOOL" -change "$id" "$to" "$(tbin $v)"
    "$OTOOL" -L "$(tbin $v)" | sed 1d | sed 's/^[[:space:]]*//; s/ (compatibility version .*//' | grep -qxF "$to" \
      || fail "the $v program does not load $to: $("$OTOOL" -L "$(tbin $v)" | sed 1d | tr '\n' ' ')"
  done
  printf '%s\n' "$T/lib/libRecaulkSystem.dylib" > "$(tbin tree-path)"
  check_loads "$(tbin rpath)" "$(tbin pkg)"
fi
runtime_half
want="$T/lib/libRecaulkSystem.dylib"
if [ "$want" = "$pkg" ]; then p=pkg
elif [ "$want" = "$(cat "$(tbin tree-path)")" ]; then p=tree
else fail "neither program loads $want"; fi
# platform: SIP strips DYLD_* from protected binaries such as /bin/sh, so none reaches the program through it on a
#           modern Mac; on 10.9 they are unset here, so only the load command finds the dylib
out="$(unset DYLD_LIBRARY_PATH DYLD_FALLBACK_LIBRARY_PATH DYLD_INSERT_LIBRARIES; "$(tbin $p)")" \
  || fail "the $p program exited non-zero: $out"
[ "$out" = "$want
$id" ] || fail "the $p program loaded '$(printf '%s' "$out" | tr '\n' ' ')', want '$want $id'"
echo "dylib-absolute-load OK"
