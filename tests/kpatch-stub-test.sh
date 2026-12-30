#!/bin/sh
# platform: host-agnostic -- builds an x86_64 program from src/kpatch/stub.c; runs it on 10.9 (RECAULK_TEST_PHASE)
# spec: docs/kernel-patch-library.md -- the entry stubs: every register and argument reaches the original as the caller left
#       it, an answer its site does not allow means the original, and once a cleared stub is quiet no thread is in the
#       handler. The last is a race, so the same test must also catch the order of steps that loses it.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror tests/c/kpatch_stub.c src/kpatch/stub.c -o "$(tbin stub)"
  "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror -DKP_TEST_READ_BEFORE_COUNT tests/c/kpatch_stub.c src/kpatch/stub.c -o "$(tbin wrong)"
  check_loads "$(tbin stub)" "$(tbin wrong)"
fi
runtime_half
"$(tbin stub)"
"$(tbin stub)" drain
# spec: docs/kernel-patch-library.md "Tests" -- one run in ten or so misses it, so up to six
i=0; rc=0
while [ "$i" -lt 6 ] && [ "$rc" = 0 ]; do i=$((i + 1)); rc=0; "$(tbin wrong)" drain > /dev/null 2>&1 || rc=$?; done
[ "$rc" = 42 ] || { echo "FAIL: reading the handler before counting in was not caught in $i runs (exit $rc)"; exit 1; }
echo "kpatch-stub OK"
