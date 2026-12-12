#!/bin/sh
# platform: host-agnostic -- builds an x86_64 program against the staged headers and librecaulk.a; runs it on 10.9 (RECAULK_TEST_PHASE)
# spec: tests/c/os_log_handles.c -- <os/log.h> declares os_log_create and os_log_type_enabled, which librecaulk.a
#       defines, and its OS_LOG_DEFAULT is the archive's non-NULL default handle, as the real API's is
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  "$CC" $FLAGS -arch x86_64 -std=c11 -Wall -Werror -isystem "$T/include/recaulk" \
    tests/c/os_log_handles.c "$T/lib/librecaulk.a" -o "$(tbin static)"
  "$CC" $FLAGS -arch x86_64 -std=c11 -Wall -Werror -isystem "$T/include/recaulk" \
    tests/c/os_log_handles.c -L"$T/lib" -lRecaulkSystem $DYLIB_RPATH -o "$(tbin dylib)"
  # spec: tests/c/os_log_handles.c -- the calls bind to the archive's definitions, not to a header's inline copy
  for s in _os_log_create _os_log_type_enabled; do
    "$NM" -u "$(tbin dylib)" | grep -qxF "$s" \
      || { echo "FAIL: the dylib-linked program does not import $s, so a header defines it inline"; exit 1; }
  done
  check_loads "$(tbin static)" "$(tbin dylib)"
fi
runtime_half
"$(tbin static)"
DYLD_LIBRARY_PATH="$T/lib" "$(tbin dylib)"
