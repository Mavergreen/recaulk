#!/bin/sh
# platform: host-agnostic -- builds x86_64 programs against librecaulk.a and libRecaulkSystem.dylib; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "Closing a socket" -- closing or dup2ing over a kqueue-registered character device (PTY)
#       while another thread polls the kqueue never triggers 10.9.5's KN_STAYQUEUED | KN_DROPPING panic,
#       from a program linking librecaulk.a and one linked against libRecaulkSystem.dylib.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
cc() { "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror "$@"; }
if compiling; then
  cc tests/c/kqueue_close_race.c "$T/lib/librecaulk.a" -o "$(tbin static)"
  cc tests/c/kqueue_close_race.c -L"$T/lib" -lRecaulkSystem $DYLIB_RPATH -o "$(tbin dylib)"
  check_loads "$(tbin static)" "$(tbin dylib)"
  for s in _kevent _close _dup2; do
    "$NM" -u "$(tbin static)" | grep -qxF "$s" \
      && { echo "FAIL: the librecaulk.a program imports $s from libSystem instead of carrying Recaulk's"; exit 1; }
  done
  for s in _kevent _kevent64 _close _dup2; do
    "$NM" -m "$(tbin dylib)" | grep -qF "(undefined) external $s (from libRecaulkSystem)" \
      || { echo "FAIL: the libRecaulkSystem.dylib program does not take $s from the dylib"; exit 1; }
  done
fi
runtime_half
fail=0
for p in static dylib; do
  out=$(DYLD_LIBRARY_PATH="$T/lib" "$(tbin $p)" kevent 2000 2>&1) && echo "$p $out" || { echo "$p kevent: $out"; fail=1; }
done
out=$(DYLD_LIBRARY_PATH="$T/lib" "$(tbin dylib)" kevent64 2000 2>&1) && echo "dylib $out" || { echo "dylib kevent64: $out"; fail=1; }
[ "$fail" = 0 ] && echo "kqueue-close-race OK"
exit $fail
