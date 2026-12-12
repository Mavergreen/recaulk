#!/bin/sh
# platform: host-agnostic -- builds x86_64 bundles linking the staged librecaulk.a and a host that loads them; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "Loadable modules and plugins" -- a copy that starts something that runs its code later (the
#       helper thread a socket close starts, pselect's per-thread kqueue key and fork handler, a dispatch block's
#       state) is pinned then, so a dlclose leaves it loaded; a copy that started none still unloads. The pin keeps
#       a global copy global and a local one local, tries once in a copy that cannot be pinned, and in a program's
#       own copy makes no dyld call at all.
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
  cc -bundle -isystem "$T/include/recaulk" tests/c/share_pin_unpinnable_bundle.c "$T/lib/librecaulk.a" $ARCHIVE_LIBS \
    -o "$(tbin u.bundle)"
  check_loads "$(tbin u.bundle)"
  cc -isystem "$T/include/recaulk" tests/c/share_pin_main.c "$T/lib/librecaulk.a" $ARCHIVE_LIBS -o "$(tbin main)"
  for s in _close _pselect _dispatch_block_create; do
    "$NM" -u "$(tbin main)" | grep -qxF "$s" \
      && { echo "FAIL: main imports $s instead of carrying Recaulk's, so this test proves nothing"; exit 1; }
  done
  check_loads "$(tbin host)" "$(tbin main)"
fi
runtime_half
h="$(tbin host)"
for c in close pselect block; do
  if out="$("$h" $c "$(tbin a.bundle)" "$(tbin b.bundle)" "$(tbin c.bundle)" 2>&1)"; then echo "$out"; else echo "FAIL: $c exited $? (142 would be the host's 30 s alarm, a hang; 138 or 139, a call into unmapped code): $out"; fail=1; fi
done
for c in global local; do
  if out="$("$h" $c "$(tbin a.bundle)" "$(tbin b.bundle)" "$(tbin c.bundle)" 2>&1)"; then echo "$out"; else echo "FAIL: $c exited $?: $out"; fail=1; fi
done
if out="$("$h" unpinnable "$(tbin u.bundle)" "$(tbin b.bundle)" "$(tbin c.bundle)" 2>&1)"; then echo "$out"; else echo "FAIL: unpinnable exited $?: $out"; fail=1; fi
if out="$("$(tbin main)" 2>&1)"; then echo "$out"; else echo "FAIL: main exited $?: $out"; fail=1; fi
[ "$fail" = 0 ] && echo "share-pin OK"
exit $fail
