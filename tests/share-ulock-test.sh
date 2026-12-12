#!/bin/sh
# platform: host-agnostic -- builds x86_64 bundles linking the staged librecaulk.a and a host that loads them; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: src/backfills/share.h -- __ulock_wait and __ulock_wake meet across Recaulk copies: a wait in one bundle,
#       loaded RTLD_LOCAL as Python loads extension modules, is woken by a wake in another, as it is within one copy;
#       a timed wait with no waker still times out in -ETIMEDOUT within its bounds; a wake on one address does not
#       stir a waiter on an address in another bucket.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
cc() { "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror "$@"; }
fail=0
if compiling; then
  cc tests/c/share_ulock_host.c -o "$(tbin host)"
  for v in a b; do
    cc -bundle tests/c/share_ulock_bundle.c "$T/lib/librecaulk.a" $ARCHIVE_LIBS -o "$(tbin $v.bundle)"
    check_loads "$(tbin $v.bundle)"
  done
  check_loads "$(tbin host)"
fi
runtime_half
h="$(tbin host)"
for c in self_wake cross_timeout cross_wake bucket_apart; do
  if out="$("$h" $c "$(tbin a.bundle)" "$(tbin b.bundle)" 2>&1)"; then echo "$out"; else echo "FAIL: $c exited $? (only 142 would be the host's 30 s alarm, a hang): $out"; fail=1; fi
done
[ "$fail" = 0 ] && echo "share-ulock OK"
exit $fail
