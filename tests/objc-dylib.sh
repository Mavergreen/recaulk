#!/bin/sh
# platform: host-agnostic -- links AppKit programs against libRecaulkObjC.dylib with the selected compiler; runs them on 10.9 (RECAULK_TEST_PHASE)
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
  "$CC" $FLAGS "$(tbin dylib.o)" -L"$T/lib" -L"$T/lib/stand-in" -lRecaulkObjC -Wl,-rpath,"$T/lib" $DYLIB_RPATH -framework AppKit -framework QuartzCore \
    -o "$(tbin dylib)"
  # spec: README.md "libRecaulkObjC.dylib" -- it exports every activation root, so a gate's root reference (the
  #       recipes' __recaulk_objc_root_<group>) binds to the dylib with -lRecaulkObjC alone, and no group's member is
  #       linked into the program a second time
  (cd "$T/lib" && "$NM" -gU librecaulk-objc.a) | awk 'NF >= 3 && $NF ~ /^___recaulk_objc_activate/ { print substr($NF, 2) }' \
    | LC_ALL=C sort -u > "$(tbin roots)"
  [ -s "$(tbin roots)" ] || bad "librecaulk-objc.a has no activation roots"
  "$NM" -gU "$L" | awk 'NF >= 3 { print substr($NF, 2) }' > "$(tbin dylib-exports)"
  while read -r r; do grep -qxF "$r" "$(tbin dylib-exports)" || echo "FAIL: libRecaulkObjC.dylib does not export _$r"; done \
    < "$(tbin roots)" | grep . && fail=1
  { while read -r r; do printf 'extern void %s(void);\nstatic void (*const root_%s)(void) __attribute__((used)) = %s;\n' \
      "$r" "$r" "$r"; done < "$(tbin roots)"; } > "$(tbin roots.c)"
  "$CC" $FLAGS -c -x c "$(tbin roots.c)" -o "$(tbin roots.o)"
  "$CC" $FLAGS "$(tbin dylib.o)" "$(tbin roots.o)" -L"$T/lib" -L"$T/lib/stand-in" -lRecaulkObjC -Wl,-rpath,"$T/lib" $DYLIB_RPATH -framework AppKit \
    -framework QuartzCore -o "$(tbin gated)"
  "$NM" -m "$(tbin gated)" | grep -q 'OBJC_CLASS_\$_Recaulk.*(__DATA' && bad "the gated program defines a Recaulk class itself"
  "$CC" $FLAGS -fblocks -Wall -Werror -DWITH_DYLIB tests/c/path_monitor.c -L"$T/lib" -L"$T/lib/stand-in" \
    -lRecaulkObjC -Wl,-rpath,"$T/lib" $DYLIB_RPATH -o "$(tbin monitor)"
  check_loads "$(tbin monitor)" "$(tbin bare)" "$(tbin dylib)" "$(tbin gated)"
fi
runtime_half
"$(tbin monitor)" || fail=1
"$(tbin bare)" bare || fail=1
"$(tbin dylib)" dylib || fail=1
# spec: README.md "libRecaulkObjC.dylib" -- a gated program linked with -lRecaulkObjC has each class once
"$(tbin gated)" dylib 2> "$(tbin gated.err)" || { cat "$(tbin gated.err)"; fail=1; }
if grep -q 'is implemented in both' "$(tbin gated.err)"; then echo "FAIL: $(grep -m1 'implemented in both' "$(tbin gated.err)")"; fail=1; fi
[ "$fail" = 0 ] && echo "objc-dylib OK"
exit $fail
