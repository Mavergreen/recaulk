#!/bin/sh
# platform: host-agnostic -- builds x86_64 programs and runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "Fixes to functions 10.9 has" -- a distant deadline still waits for a signal.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  for v in static dylib; do
    if [ "$v" = static ]; then set -- -lpthread "$T/lib/librecaulk.a"; else set -- -L"$T/lib" -lRecaulkSystem $DYLIB_RPATH; fi
    "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror -isystem "$T/include/recaulk" tests/c/pthread_long_wait.c "$@" -o "$(tbin "$v")"
    check_loads "$(tbin "$v")"
    "$NM" -u "$(tbin "$v")" > "$(tbin "$v").imports"
    if grep -qx _pthread_cond_timedwait "$(tbin "$v").imports"; then
      echo "FAIL: $v calls the uncorrected wait" >&2
      exit 1
    fi
  done
fi
runtime_half
for v in static dylib; do
  DYLD_LIBRARY_PATH="$T/lib" "$(tbin "$v")"
done
echo "pthread-long-wait OK"
