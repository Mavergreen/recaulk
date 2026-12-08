#!/bin/sh
# platform: host-agnostic -- builds x86_64 bundles linking the staged librecaulk.a and a host that loads them; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: build/state-inventory.txt (socket_close.o's pending, per-copy) -- a socket read in one Recaulk copy and
#       closed, or dup2'd over, in another, each a bundle loaded RTLD_LOCAL as Python loads extension modules, never
#       hangs: read takes no part in close's pending count, and the closing copy's own helper releases descriptors,
#       which wakes the process's drain whichever copy the reader is in. So pending need not be shared. The same race
#       closed with libSystem's close must hang, or the harness did not make the race here: then the Recaulk cases
#       still run, and a hang in one still FAILs, but if they pass the test SKIPs (inconclusive), not a pass.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
cc() { "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror "$@"; }
fail=0
if compiling; then
  cc tests/c/share_socket_close_host.c -o "$(tbin host)"
  for v in a b; do
    cc -bundle tests/c/share_socket_close_bundle.c "$T/lib/librecaulk.a" $ARCHIVE_LIBS -o "$(tbin $v.bundle)"
    check_loads "$(tbin $v.bundle)"
    # spec: src/backfills/socket_close.c -- each bundle closes with its own copy's close and dup2, not libSystem's
    for s in _close _dup2; do
      "$NM" -u "$(tbin $v.bundle)" | grep -qxF "$s" \
        && { echo "FAIL: bundle $v imports $s from libSystem instead of carrying Recaulk's, so this test proves nothing"; exit 1; }
    done
  done
  check_loads "$(tbin host)"
fi
runtime_half
h="$(tbin host)"
# platform: MEASURED 2026-12-08 on 10.9.5, libSystem's close hung within 20 of 3000 iterations in 6 of 6 runs; another
#           machine's timing (a KVM guest's) may not make the race, and then this test cannot tell anything
rc=0; out="$("$h" close "$(tbin a.bundle)" - 3000 2>&1)" || rc=$?
reproduced=0
case $rc in
  3) reproduced=1; echo "ok control: libSystem's close hangs the race ($out)" ;;
  0) echo "note: libSystem's close never hung in 3000 races here, so this machine may not make the race: $out" ;;
  *) echo "FAIL: the libSystem control exited $rc (want 3, a close blocked >2 s): $out"; exit 1 ;;
esac
# spec: src/backfills/socket_close.c -- sc_read calls the system's read in either copy, so the closing copy is the
#       variable under test: "a a" closes in the reader's own copy, "a b" in another
for how in close dup2; do
  for pair in "a a" "a b"; do
    set -- $pair
    if out="$("$h" $how "$(tbin $1.bundle)" "$(tbin $2.bundle)" 2000 2>&1)"; then echo "$out"; else echo "FAIL: $how read in $1, closed in $2 exited $? (3: a close blocked >2 s; 142: the host's 30 s alarm): $out"; fail=1; fi
  done
done
[ "$fail" = 0 ] || exit 1
if [ "$reproduced" = 0 ]; then
  echo "SKIP: the Recaulk cases did not hang, but libSystem's close did not hang either, so this machine does not make the race and whether a close in another copy hangs is inconclusive"
  exit 77
fi
echo "share-socket-close OK"
