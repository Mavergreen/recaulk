#!/bin/sh
# platform: host-agnostic -- links AppKit programs against libRecaulkObjC.dylib with clang22; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "libRecaulkObjC.dylib" -- the dylib exports every name tests/fixtures/objc-dylib-gaps.txt lists
#       (JavaFX 25's natives' imports 10.9 lacks), itself or through libRecaulkSystem.dylib and libRecaulkAppKit.dylib,
#       which it re-exports; each later class it stands in for is exported under that class's name; loading it activates
#       every group, so a program linked with it answers each later selector, and each C name, class and selector
#       behaves as README.md says (tests/c/objc_dylib.m). A program linked without it answers none of them.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
L="$T/lib/libRecaulkObjC.dylib"
fail=0
bad() { echo "FAIL: $*"; fail=1; }
if compiling; then
  [ -f "$L" ] || { echo "FAIL: the stage has no lib/libRecaulkObjC.dylib"; exit 1; }
  [ "$("$OTOOL" -D "$L" | sed -n 2p)" = @rpath/libRecaulkObjC.dylib ] || bad "the install name is not @rpath/libRecaulkObjC.dylib"
  "$OTOOL" -l "$L" > "$(tbin loads)"
  for r in "$T/lib/libRecaulkSystem.dylib" "$T/lib/stand-in/libRecaulkAppKit.dylib"; do
    n="$("$OTOOL" -D "$r" | sed -n 2p)"
    grep -A2 LC_REEXPORT_DYLIB "$(tbin loads)" | grep -qF "name $n " || bad "libRecaulkObjC.dylib does not re-export $n"
  done
  "$NM" -gU "$L" "$T/lib/libRecaulkSystem.dylib" "$T/lib/stand-in/libRecaulkAppKit.dylib" | awk 'NF >= 3 { print $NF }' \
    | LC_ALL=C sort -u > "$(tbin exports)"
  grep -v '^#' tests/fixtures/objc-dylib-gaps.txt | while read -r s; do
    grep -qxF -- "$s" "$(tbin exports)" || echo "$s"
  done > "$(tbin missing)"
  [ ! -s "$(tbin missing)" ] || bad "libRecaulkObjC.dylib does not export: $(tr '\n' ' ' < "$(tbin missing)")"
  # spec: build/objc-dylib-aliases.txt -- each alias is the stand-in's own class object
  grep -v '^#' build/objc-dylib-aliases.txt | awk 'NF' | while read -r mine theirs; do
    a="$("$NM" -gU "$L" | awk -v s="_OBJC_CLASS_\$_$theirs" '$NF == s { print $1 }')"
    b="$("$NM" -gU "$L" | awk -v s="_OBJC_CLASS_\$_$mine" '$NF == s { print $1 }')"
    [ -n "$a" ] && [ "$a" = "$b" ] || echo "FAIL: _OBJC_CLASS_\$_$theirs is not $mine's class object"
  done | grep . && fail=1
  "$CC" $FLAGS -fno-objc-arc -fblocks -Wall -Werror -c tests/c/objc_dylib.m -o "$(tbin bare.o)"
  "$CC" $FLAGS "$(tbin bare.o)" -framework AppKit -framework QuartzCore -o "$(tbin bare)"
  "$CC" $FLAGS -fno-objc-arc -fblocks -Wall -Werror -DWITH_DYLIB -c tests/c/objc_dylib.m -o "$(tbin dylib.o)"
  "$CC" $FLAGS "$(tbin dylib.o)" -L"$T/lib" -lRecaulkObjC -Wl,-rpath,"$T/lib" -framework AppKit -framework QuartzCore \
    -o "$(tbin dylib)"
  check_loads "$(tbin bare)" "$(tbin dylib)"
fi
runtime_half
"$(tbin bare)" bare || fail=1
"$(tbin dylib)" dylib || fail=1
[ "$fail" = 0 ] && echo "objc-dylib OK"
exit $fail
