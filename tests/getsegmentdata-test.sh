#!/bin/sh
# platform: host-agnostic -- builds x86_64 programs and a dylib, each with a 16-character segment; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "Fixes to functions 10.9 has" -- getsegmentdata answers as modern libmacho's does: __PAGEZERO is
#       NULL with its 4 GB size, where 10.9's answers with __TEXT's address and size and JavaScriptCore (Claude Code
#       2.1.339) refuses to start. Through librecaulk.a and libRecaulkSystem.dylib, with Recaulk's headers and
#       without, and in a -no_pie program; and the same program against 10.9's own still fails, so the test sees
#       the defect it pins.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
cc() { "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror "$@"; }
variants="static static-plain static-nopie dylib dylib-plain"
if compiling; then
  blob="$(tbin blob)"
  printf 'getsegmentdata\n' > "$blob"
  seg="-Wl,-sectcreate,__SIXTEENCHARSEG,__blob,$blob"
  cc -dynamiclib -install_name @executable_path/libgetsegmentdata.dylib tests/c/getsegmentdata_lib.c $seg \
    -o "$(dirname "$blob")/libgetsegmentdata.dylib"
  lib="-L$(dirname "$blob") -lgetsegmentdata"
  for v in $variants system system-nopie; do
    case $v in
      static) set -- -isystem "$T/include/recaulk" "$T/lib/librecaulk.a" ;;
      static-plain) set -- "$T/lib/librecaulk.a" ;;
      static-nopie) set -- -DRECAULK_TEST_NOPIE -Wl,-no_pie -isystem "$T/include/recaulk" "$T/lib/librecaulk.a" ;;
      dylib) set -- -isystem "$T/include/recaulk" -L"$T/lib" -lRecaulkSystem $DYLIB_RPATH ;;
      dylib-plain) set -- -L"$T/lib" -lRecaulkSystem $DYLIB_RPATH ;;
      system) set -- ;;
      system-nopie) set -- -DRECAULK_TEST_NOPIE -Wl,-no_pie ;;
    esac
    # shellcheck disable=SC2086 # seg and lib are word lists
    cc tests/c/getsegmentdata.c $seg $lib "$@" -o "$(tbin $v)"
    check_loads "$(tbin $v)"
  done
fi
runtime_half
fail=0
for v in $variants; do
  out="$(DYLD_LIBRARY_PATH="$T/lib" "$(tbin $v)" 2>&1)" || { echo "FAIL $v: $out"; fail=1; continue; }
  echo "ok $v: $out"
done
# platform: measured on 10.9.5 (libmacho 845): getsegmentdata(mh, "__PAGEZERO") is mh with __TEXT's size, in a PIE
#           and in a -no_pie program alike; and it answers NULL for the truncated header's __TEXT, which has no
#           sections. Those two failures, and no other, are 10.9's own.
for v in system system-nopie; do
  if out="$("$(tbin $v)" 2>&1)"; then
    echo "FAIL $v: 10.9's own getsegmentdata passed, so this test no longer sees the defect it pins: $out"; fail=1
    continue
  fi
  fails="$(printf '%s\n' "$out" | grep '^FAIL: ' || :)"
  if [ "$(printf '%s\n' "$fails" | grep -c .)" = 2 ] && printf '%s\n' "$fails" | grep -q '^FAIL: __PAGEZERO is ' \
     && printf '%s\n' "$fails" | grep -q "^FAIL: the truncated header's own __TEXT is "; then
    echo "ok $v: 10.9's own fails as expected, on __PAGEZERO and the truncated header's __TEXT"
  else
    echo "FAIL $v: 10.9's own did not fail on exactly __PAGEZERO and the truncated header's __TEXT: $out"; fail=1
  fi
done
[ "$fail" = 0 ] && echo "getsegmentdata OK"
exit $fail
