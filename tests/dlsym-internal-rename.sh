#!/bin/sh
# platform: host-agnostic -- reads librecaulk.a and libRecaulkSystem.dylib with nm and links an x86_64 program against
#           the archive; runs it on 10.9 (RECAULK_TEST_PHASE)
# spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md section 2 "Recaulk's own lookups bypass the fallback" --
#       every member of librecaulk.a calls the system's dlsym through ___recaulk_system_dlsym, defined once
#       (recaulk-system_dlsym.o), which finds libdyld's at run time; no member imports _dlsym, which librecaulk.a's
#       dlsym override defines, so a link takes that override only when it asks for it; the dylib is as it was
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
D="$(mktemp -d "${TMPDIR:-/tmp}/dlsym-internal-rename.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }
dflt=recaulk-system_dlsym.o

if compiling; then
  # platform: nm -A prefixes each line with the archive's path, and one holding a space would split the fields, so it
  #           reads the archive from the archive's own directory
  (cd "$T/lib" && "$NM" -m -A librecaulk.a) > "$D/archive.nm" || { echo "FAIL: $NM -m cannot read librecaulk.a"; exit 1; }
  member() { awk '{ m = $1; sub(/^.*\.a:/, "", m); sub(/:$/, "", m); print m }'; }

  importers="$(awk '/\(undefined\)/ && $NF == "_dlsym"' "$D/archive.nm" | member | LC_ALL=C sort -u | tr '\n' ' ')"
  [ -z "$importers" ] || bad "no-member-imports-dlsym: these members import _dlsym, which would pull the dlsym override into their links: $importers"
  awk -v m="$dflt" '/\(undefined\)/ && $NF == "_NSLookupSymbolInImage" && index($1, m ":")' "$D/archive.nm" | grep -q . \
    || bad "no-member-imports-dlsym: $dflt does not import _NSLookupSymbolInImage, so it finds no system dlsym"
  awk '/\(undefined\)/ && $NF == "___recaulk_system_dlsym"' "$D/archive.nm" | grep -q . \
    || bad "no-member-imports-dlsym: no member calls ___recaulk_system_dlsym, so this test reads nothing"

  defs="$(awk '!/\(undefined\)/ && $NF == "___recaulk_system_dlsym"' "$D/archive.nm")"
  [ "$(printf '%s\n' "$defs" | grep -c .)" = 1 ] \
    || bad "defined-once: librecaulk.a defines ___recaulk_system_dlsym $(printf '%s\n' "$defs" | grep -c .) times (want once)"
  case "$(printf '%s\n' "$defs" | member)" in
    "$dflt") ;;
    *) bad "defined-once: ___recaulk_system_dlsym is defined in $(printf '%s\n' "$defs" | member | tr '\n' ' '), not $dflt" ;;
  esac
  printf '%s\n' "$defs" | grep -q 'private external' \
    || bad "defined-once: $dflt's ___recaulk_system_dlsym is not private external, so a consumer could export it: $defs"

  "$NM" -m "$T/lib/libRecaulkSystem.dylib" > "$D/dylib.nm" || { echo "FAIL: $NM -m cannot read libRecaulkSystem.dylib"; exit 1; }
  grep -qF '(undefined) external _dlsym (from libSystem)' "$D/dylib.nm" \
    || bad "dylib-untouched: libRecaulkSystem.dylib does not import _dlsym from libSystem"
  ! grep -E ' external ___recaulk_system_dlsym$' "$D/dylib.nm" | grep -v 'non-external' | grep -q . \
    || bad "dylib-untouched: libRecaulkSystem.dylib exports ___recaulk_system_dlsym"

  cat > "$D/plain.c" <<'X'
#include <stddef.h>
#include <sys/select.h>
#include <time.h>
int main(void) {
  struct timespec zero = {0, 0};
  fd_set r;
  FD_ZERO(&r);
  return pselect(0, &r, NULL, NULL, &zero, NULL);
}
X
  "$CC" $FLAGS -arch x86_64 -Wall -Werror "$D/plain.c" "$T/lib/librecaulk.a" $ARCHIVE_LIBS -o "$(tbin plain)" \
    || { echo "FAIL: plain-link-unchanged: a program calling pselect does not link against librecaulk.a"; exit 1; }
  check_loads "$(tbin plain)" || fail=1
  "$NM" -m "$(tbin plain)" > "$D/plain.nm"
  ! awk '$NF == "_dlsym"' "$D/plain.nm" | grep -q . \
    || bad "plain-link-unchanged: the program, which calls no dlsym, names _dlsym: $(awk '$NF == "_dlsym"' "$D/plain.nm")"
  ! awk '$NF ~ /^___recaulk_dlsym_/' "$D/plain.nm" | grep -q . \
    || bad "plain-link-unchanged: the program carries a ___recaulk_dlsym_ symbol: $(awk '$NF ~ /^___recaulk_dlsym_/ { print $NF }' "$D/plain.nm" | tr '\n' ' ')"
  awk '!/\(undefined\)/ && $NF == "___recaulk_system_dlsym"' "$D/plain.nm" | grep -q . \
    || bad "plain-link-unchanged: the program does not carry the ___recaulk_system_dlsym its pselect calls"
  awk '!/\(undefined\)/ && $NF == "___recaulk_pselect"' "$D/plain.nm" | grep -q . \
    || bad "plain-link-unchanged: the program does not carry librecaulk.a's pselect, so this case reads nothing"
fi
[ "$fail" = 0 ] || exit 1
runtime_half
out="$("$(tbin plain)" 2>&1)" && rc=0 || rc=$?
[ "$rc" = 0 ] || { echo "FAIL: plain-link-unchanged: the pselect program exited $rc: $out"; exit 1; }
echo "dlsym-internal-rename OK"
