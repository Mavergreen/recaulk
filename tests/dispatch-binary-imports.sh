#!/bin/sh
# platform: host-agnostic -- build on any host and run on 10.9 (RECAULK_TEST_PHASE)
# spec: PROVENANCE.md "Dispatch class imports" -- compare a clean process with two binary clients.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
tmp="$(mktemp -d "${TMPDIR:-/tmp}/dispatch-imports.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
lib=libRecaulkSystem.dylib
if compiling; then
  compile() { "$CC" $FLAGS -arch x86_64 -Wall -Werror -fblocks "$@"; }
  src=tests/c/dispatch_binary_imports.m
  # spec: PROVENANCE.md "Dispatch class imports" -- link only. Give both clients the same imports even when the built library lacks them.
  compile -dynamiclib -install_name "@rpath/$lib" -x c - -o "$(tbin link-only.dylib)" <<'C'
char queueClass __asm("_OBJC_CLASS_$_OS_dispatch_queue");
char sourceClass __asm("_OBJC_CLASS_$_OS_dispatch_source");
C
  compile "$src" -framework Foundation -o "$(tbin clean)"
  for client in linked second; do
    kind=
    if [ "$client" = second ]; then kind='-bundle -DSECOND'; fi
    compile -DIMPORTS $kind "$src" "$(tbin link-only.dylib)" -framework Foundation $DYLIB_RPATH -o "$(tbin "$client")"
    "$NM" -u "$(tbin "$client")" > "$tmp/imports"
    for name in queue source; do
      grep -F '_OBJC_CLASS_$_OS_dispatch_'"$name" "$tmp/imports" || exit 1
    done
  done
  check_loads "$(tbin clean)" "$(tbin linked)" "$(tbin second)"
fi
runtime_half
"$(tbin clean)" > "$tmp/clean"
cat "$tmp/clean" "$tmp/clean" > "$tmp/expected"
rc=0
DYLD_LIBRARY_PATH="$T/lib" "$(tbin linked)" "$T/lib/$lib" "$(tbin second)" > "$tmp/linked" 2> "$tmp/log" || rc=$?
cat "$tmp/log" >&2
[ "$rc" = 0 ] || exit "$rc"
if grep 'implemented in both' "$tmp/log"; then exit 1; fi
diff -u "$tmp/expected" "$tmp/linked"
echo 'dispatch-binary-imports OK'
