#!/bin/sh
# platform: host-agnostic -- builds x86_64 bundles linking the staged librecaulk.a and a host that loads them, with the staged libRecaulkSystem.dylib; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: src/backfills/share.h -- every Recaulk copy in a process uses one block per (id, version): the first image
#       in dyld order whose __recaulk_share section carries it, pinned at first use. Bundles dlopen'ed RTLD_LOCAL by
#       a host that links no Recaulk, as Python loads extension modules, each linking librecaulk.a; a program with
#       one copy; and libRecaulkSystem.dylib loaded after a bundle.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
cc() { "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror -Isrc/backfills "$@"; }
bundle() { cc -bundle tests/c/share_anchor_bundle.c "$@" "$T/lib/librecaulk.a" $ARCHIVE_LIBS; }
fail=0
bad() { echo "FAIL: $*"; fail=1; }
if compiling; then
  cc tests/c/share_anchor_host.c -o "$(tbin host)"
  for v in a b c; do bundle -o "$(tbin $v.bundle)"; done
  bundle -DRECAULK_SHARE_TEST_V=2 -o "$(tbin v2.bundle)"
  bundle -DRECAULK_SHARE_TEST_WIDE -o "$(tbin wide.bundle)"
  bundle -DRECAULK_SHARE_TEST_FOREIGN -o "$(tbin foreign.bundle)"
  # spec: src/backfills/share.c -- the race copy links its own share.c, whose lookup calls the bundle back at each
  #       step (share.c's test hook); the archive's share.o is then never loaded
  bundle -DRECAULK_SHARE_TEST_RACE -DRECAULK_SHARE_TEST_HOOK=share_test_hook src/backfills/share.c \
    -o "$(tbin race.bundle)"
  # spec: src/backfills/share.h -- the section is kept through dead-stripping and LTO
  bundle -dead_strip -flto -o "$(tbin lto.bundle)"
  cc -DRECAULK_SHARE_TEST_MAIN tests/c/share_anchor_bundle.c "$T/lib/librecaulk.a" $ARCHIVE_LIBS -o "$(tbin single)"
  cp "$T/lib/libRecaulkSystem.dylib" "$(tbin libRecaulkSystem.dylib)"
  check_loads "$(tbin host)" "$(tbin single)" "$(tbin libRecaulkSystem.dylib)"
  for v in a b c v2 wide foreign race lto; do check_loads "$(tbin $v.bundle)"; done
  for v in a b c v2 wide foreign lto; do
    # spec: src/backfills/share.h -- no_export: a bundle linking librecaulk.a exports its own probe and nothing of
    #       Recaulk's
    got="$("$NM" -gU "$(tbin $v.bundle)" | awk 'NF >= 3 { print $NF }' | tr '\n' ' ')"
    [ "$got" = "_probe_block " ] || bad "no_export: $v.bundle exports $got, not only _probe_block"
    "$OTOOL" -l "$(tbin $v.bundle)" | grep -q 'sectname __recaulk_share' \
      || bad "$v.bundle has no __recaulk_share section"
  done
  [ "$fail" = 0 ] && echo "ok no_export, dead_strip_lto: each bundle exports only _probe_block and carries __recaulk_share"
  # spec: src/backfills/share.h -- libRecaulkSystem.dylib carries the lookup, unexported; the host reaches it through
  #       its symbol's offset from the dylib's header, read here, so the run half loads this very copy of the dylib
  addr="$("$NM" "$(tbin libRecaulkSystem.dylib)" | awk '$NF == "___recaulk_share_block" { print $1 }')"
  [ -n "$addr" ] || { echo "FAIL: the staged libRecaulkSystem.dylib lists no ___recaulk_share_block: this test needs its local symbols (was it strip -x'ed?), or share.o is not in it"; exit 1; }
  text="$("$OTOOL" -l "$(tbin libRecaulkSystem.dylib)" | awk '$1 == "segname" && $2 == "__TEXT" { s = 1 } s && $1 == "vmaddr" { print $2; exit }')"
  printf '0x%x\n' "$((0x$addr - text))" > "$(tbin dylib-offset)"
  [ "$fail" = 0 ] || exit 1
fi
runtime_half
h="$(tbin host)"
run() {
  if out="$("$h" "$@" 2>&1)"; then echo "$out"; else echo "FAIL: $1 exited $? (only 142 would be the host's 30 s alarm, a hang): $out"; fail=1; fi
}
run same_block "$(tbin a.bundle)" "$(tbin b.bundle)"
run global_stays_global "$(tbin a.bundle)" "$(tbin b.bundle)"
i=0
while [ $i -lt 20 ]; do
  out="$("$h" concurrent_first_use "$(tbin a.bundle)" "$(tbin b.bundle)" 2>&1)" || { echo "run $i: $out"; fail=1; break; }
  i=$((i + 1))
done
[ $i = 20 ] && echo "$out (20 runs)"
run dlclose_anchor "$(tbin a.bundle)" "$(tbin b.bundle)" "$(tbin c.bundle)"
run version_mismatch "$(tbin a.bundle)" "$(tbin b.bundle)" "$(tbin v2.bundle)"
run size_mismatch "$(tbin a.bundle)" "$(tbin b.bundle)" "$(tbin wide.bundle)"
run race_shift "$(tbin a.bundle)" "$(tbin v2.bundle)" "$(tbin race.bundle)"
run race_unload "$(tbin a.bundle)" "$(tbin b.bundle)" "$(tbin race.bundle)"
run stable_dladdr_fail "$(tbin a.bundle)" "$(tbin b.bundle)" "$(tbin race.bundle)"
run unpinnable "$(tbin a.bundle)" "$(tbin b.bundle)" "$(tbin race.bundle)"
run same_block "$(tbin lto.bundle)" "$(tbin b.bundle)"
run foreign_abi "$(tbin foreign.bundle)" "$(tbin b.bundle)"
run dylib_after_bundle "$(tbin a.bundle)" "$(tbin b.bundle)" "$(tbin libRecaulkSystem.dylib)" "$(cat "$(tbin dylib-offset)")"
out="$("$(tbin single)" 2>&1)" && echo "$out" || { echo "$out"; fail=1; }
[ "$fail" = 0 ] && echo "share-anchor OK"
exit $fail
