#!/bin/sh
# platform: host-agnostic -- builds x86_64 bundles linking the staged librecaulk.a and a host that loads them; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: src/backfills/continuous_time.c -- every Recaulk copy in a process reports one mach_continuous_time: a copy
#       loaded RTLD_LOCAL, as Python loads extension modules, whose time of day runs a day ahead (as a copy loaded
#       after a day's sleep would measure) reports what the first copy does; 1e5 reads alternating the copies never
#       step back; each copy's continuous clock_gettime and clock_gettime_nsec_np agree with mach_continuous_time in ns;
#       a copy whose measurement fails after another copy published reports the published offset, not none.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
# spec: README.md "How to use" -- Recaulk's headers declare clockid_t and the clocks 10.9's time.h lacks
cc() { "$CC" $FLAGS -arch x86_64 -isystem "$T/include/recaulk" -Wall -Wextra -Werror "$@"; }
fail=0
if compiling; then
  cc tests/c/share_continuous_time_host.c -o "$(tbin host)"
  cc -bundle tests/c/share_continuous_time_bundle.c "$T/lib/librecaulk.a" $ARCHIVE_LIBS -o "$(tbin a.bundle)"
  cc -bundle -DSKEW_TOD tests/c/share_continuous_time_bundle.c "$T/lib/librecaulk.a" $ARCHIVE_LIBS -o "$(tbin b.bundle)"
  cc -bundle -DFAIL_TOD tests/c/share_continuous_time_bundle.c "$T/lib/librecaulk.a" $ARCHIVE_LIBS -o "$(tbin c.bundle)"
  check_loads "$(tbin host)" "$(tbin a.bundle)" "$(tbin b.bundle)" "$(tbin c.bundle)"
fi
runtime_half
h="$(tbin host)"
for c in agree monotonic clocks; do
  if out="$("$h" $c "$(tbin a.bundle)" "$(tbin b.bundle)" 2>&1)"; then echo "$out"; else echo "FAIL: $c exited $? (only 142 would be the host's 30 s alarm, a hang): $out"; fail=1; fi
done
if out="$("$h" retry "$(tbin b.bundle)" "$(tbin c.bundle)" 2>&1)"; then echo "$out"; else echo "FAIL: retry exited $?: $out"; fail=1; fi
[ "$fail" = 0 ] && echo "share-continuous-time OK"
exit $fail
