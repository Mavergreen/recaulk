#!/bin/sh
# platform: host-agnostic -- builds x86_64 programs against libRecaulkSystem.dylib and the system alone; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "OS version" -- libRecaulkSystem.dylib's sysctlbyname answers kern.osproductversion with 10.9.5,
#       a name 10.9's kernel does not know, as 10.9 answers its own read-only strings; every other name is the
#       system's. The same program against 10.9's own still gets ENOENT, so the test sees the gap it fills.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
cc() { "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror "$@"; }
if compiling; then
  cc tests/c/osproductversion.c -L"$T/lib" -lRecaulkSystem $DYLIB_RPATH -o "$(tbin dylib)"
  cc tests/c/osproductversion.c -o "$(tbin system)"
  check_loads "$(tbin dylib)" "$(tbin system)"
  "$NM" -m "$(tbin dylib)" | grep -qF "(undefined) external _sysctlbyname (from libRecaulkSystem)" \
    || { echo "FAIL: the libRecaulkSystem.dylib program does not take _sysctlbyname from the dylib"; exit 1; }
fi
runtime_half
fail=0
# platform: SIP strips DYLD_* from protected binaries such as /bin/sh, so it is set where the program is exec'd
if out="$(DYLD_LIBRARY_PATH="$T/lib" "$(tbin dylib)" fixed 2>&1)"; then echo "ok dylib: $out"; else echo "FAIL dylib: $out"; fail=1; fi
# platform: measured on 10.9.5 (xnu-2422.115.15): sysctl kern.osproductversion is an unknown name
if out="$("$(tbin system)" defect 2>&1)"; then echo "ok system: 10.9's own: $out"; else echo "FAIL system: $out"; fail=1; fi
[ "$fail" = 0 ] && echo "osproductversion OK"
exit $fail
