#!/bin/sh
# platform: host-agnostic -- builds x86_64 bundles linking the staged librecaulk.a and a host that loads them; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: src/backfills/share.h -- posix_spawn chdir actions recorded in one Recaulk copy are carried out by another:
#       a chdir action added in one bundle, loaded RTLD_LOCAL as Python loads extension modules, is taken by a
#       posix_spawn in another; a destroyed actions object leaves nothing for a later object at its address; a
#       spawn with no actions object never looks the block up.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
cc() { "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror "$@"; }
fail=0
if compiling; then
  cc tests/c/share_spawn_chdir_host.c -o "$(tbin host)"
  for v in a b c; do
    cc -bundle tests/c/share_spawn_chdir_bundle.c "$T/lib/librecaulk.a" $ARCHIVE_LIBS -o "$(tbin $v.bundle)"
    check_loads "$(tbin $v.bundle)"
  done
  check_loads "$(tbin host)"
fi
runtime_half
h="$(tbin host)"
for c in self_chdir cross_chdir destroy_across destroy_forgets no_actions_no_lookup; do
  if out="$("$h" $c "$(tbin a.bundle)" "$(tbin b.bundle)" "$(tbin c.bundle)" 2>&1)"; then echo "$out"; else echo "FAIL: $c exited $? (only 142 would be the host's 30 s alarm, a hang): $out"; fail=1; fi
done
[ "$fail" = 0 ] && echo "share-spawn-chdir OK"
exit $fail
