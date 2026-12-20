#!/bin/sh
# platform: host-agnostic -- builds x86_64 programs against libRecaulkSystem.dylib and the system alone; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "Memory footprint" -- libRecaulkSystem.dylib's task_info answers TASK_VM_INFO's phys_footprint,
#       internal plus compressed, for a caller that asks for it, where 10.9's kernel stops before it; the 10.9 SDK's
#       count and every other flavor are the system's. The same program against 10.9's own still gets 36 words, so
#       the test sees the gap it fills.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
cc() { "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror "$@"; }
if compiling; then
  cc tests/c/task_vm_info.c -L"$T/lib" -lRecaulkSystem $DYLIB_RPATH -o "$(tbin dylib)"
  cc tests/c/task_vm_info.c -o "$(tbin system)"
  check_loads "$(tbin dylib)" "$(tbin system)"
  "$NM" -m "$(tbin dylib)" | grep -qF "(undefined) external _task_info (from libRecaulkSystem)" \
    || { echo "FAIL: the libRecaulkSystem.dylib program does not take _task_info from the dylib"; exit 1; }
fi
runtime_half
fail=0
# platform: SIP strips DYLD_* from protected binaries such as /bin/sh, so it is set where the program is exec'd
if out="$(DYLD_LIBRARY_PATH="$T/lib" "$(tbin dylib)" fixed 2>&1)"; then echo "ok dylib: $out"; else echo "FAIL dylib: $out"; fail=1; fi
# platform: measured on 10.9.5 (xnu-2422.115.15): TASK_VM_INFO with the macOS 26.1 SDK's count returns 36 words
if out="$("$(tbin system)" defect 2>&1)"; then echo "ok system: 10.9's own: $out"; else echo "FAIL system: $out"; fail=1; fi
[ "$fail" = 0 ] && echo "task-vm-info OK"
exit $fail
