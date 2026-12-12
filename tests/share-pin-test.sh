#!/bin/sh
# platform: host-agnostic -- builds x86_64 bundles linking the staged librecaulk.a and a host that loads them; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "Loadable modules and plugins" -- a copy that starts something that runs its code later (the
#       helper thread a socket close starts, pselect's per-thread kqueue key and fork handler, a dispatch block's
#       state) is pinned then, so a dlclose leaves it loaded; a copy that started none still unloads.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
cc() { "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror "$@"; }
fail=0
if compiling; then
  cc tests/c/share_pin_host.c -o "$(tbin host)"
  for v in a b c; do
    cc -bundle -isystem "$T/include/recaulk" tests/c/share_pin_bundle.c "$T/lib/librecaulk.a" $ARCHIVE_LIBS -o "$(tbin $v.bundle)"
    check_loads "$(tbin $v.bundle)"
    # spec: tests/c/share_pin_bundle.c -- each bundle closes and waits with its own copy's close and pselect
    for s in _close _pselect _dispatch_block_create; do
      "$NM" -u "$(tbin $v.bundle)" | grep -qxF "$s" \
        && { echo "FAIL: bundle $v imports $s instead of carrying Recaulk's, so this test proves nothing"; exit 1; }
    done
  done
  check_loads "$(tbin host)"
fi
runtime_half
h="$(tbin host)"
for c in close pselect block; do
  if out="$("$h" $c "$(tbin a.bundle)" "$(tbin b.bundle)" "$(tbin c.bundle)" 2>&1)"; then echo "$out"; else echo "FAIL: $c exited $? (142 would be the host's 30 s alarm, a hang; 138 or 139, a call into unmapped code): $out"; fail=1; fi
done
[ "$fail" = 0 ] && echo "share-pin OK"
exit $fail
