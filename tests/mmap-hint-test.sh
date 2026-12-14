#!/bin/sh
# platform: host-agnostic -- builds x86_64 programs against librecaulk.a, libRecaulkSystem.dylib and the system alone; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "Fixes to functions 10.9 has" -- mmap with a free address hint and no MAP_FIXED returns the hint,
#       which 10.9's own does not when the hint lies in the first free hole of the address space (jdk-25: hotspot's
#       ZGC reservation gives up); an occupied hint falls back and leaves the mapping there alone; MAP_FIXED, no
#       hint and failing calls are as the system's; MAP_JIT, which 10.9 refuses, is dropped; a success leaves errno alone;
#       and no call takes dyld's lock (no dlopen or dlsym). Through librecaulk.a and libRecaulkSystem.dylib; and the same
#       program against 10.9's own still misses, so the test sees the defect it pins.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
cc() { "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror "$@"; }
if compiling; then
  for v in static dylib system; do
    case $v in
      static) set -- "$T/lib/librecaulk.a" ;;
      dylib) set -- -L"$T/lib" -lRecaulkSystem $DYLIB_RPATH ;;
      system) set -- ;;
    esac
    cc tests/c/mmap_hint.c "$@" -o "$(tbin $v)"
    check_loads "$(tbin $v)"
  done
  cc -DRECAULK_COUNT_DL tests/c/mmap_hint.c "$T/lib/librecaulk.a" -o "$(tbin nodl)"
  check_loads "$(tbin nodl)"
fi
runtime_half
fail=0
for v in static dylib; do
  if out="$(DYLD_LIBRARY_PATH="$T/lib" "$(tbin $v)" fixed 2>&1)"; then echo "ok $v: $(echo $out)"; else echo "FAIL $v: $out"; fail=1; fi
done
if out="$("$(tbin nodl)" nodl 2>&1)"; then echo "ok nodl: $(echo $out)"; else echo "FAIL nodl: $out"; fail=1; fi
# platform: measured on 10.9.5 (xnu-2422.115.15): a hint in the first free hole is never honoured
if out="$("$(tbin system)" defect 2>&1)"; then echo "ok system: 10.9's own misses: $out"; else echo "FAIL system: $out"; fail=1; fi
[ "$fail" = 0 ] && echo "mmap-hint OK"
exit $fail
