#!/bin/sh
# platform: host-agnostic -- runs a program on 10.9 (RECAULK_TEST_PHASE); reads librecaulk.a and
#           libRecaulkSystem.dylib with nm and links that x86_64 program against the archive
# spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md section 2 "Recaulk's own lookups bypass the fallback" --
#       every member of librecaulk.a calls the system's dlsym through ___recaulk_system_dlsym, whose weak default
#       (recaulk-system_dlsym_default.o, the one member left importing _dlsym) jumps to libSystem's; the dylib is as it was
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
D="$(mktemp -d "${TMPDIR:-/tmp}/dlsym-internal-rename.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }
dflt=recaulk-system_dlsym_default.o

if compiling; then
  # platform: nm -A prefixes each line with the archive's path, and one holding a space would split the fields, so it
  #           reads the archive from the archive's own directory
  (cd "$T/lib" && "$NM" -m -A librecaulk.a) > "$D/archive.nm" || { echo "FAIL: $NM -m cannot read librecaulk.a"; exit 1; }
  member() { awk '{ m = $1; sub(/^.*\.a:/, "", m); sub(/:$/, "", m); print m }'; }

  importers="$(awk '/\(undefined\)/ && $NF == "_dlsym"' "$D/archive.nm" | member | LC_ALL=C sort -u)"
  others="$(printf '%s\n' "$importers" | grep -vxF "$dflt" | tr '\n' ' ')" || :
  [ -z "$others" ] || bad "no-member-imports-dlsym: these members still import _dlsym, not ___recaulk_system_dlsym: $others"
  printf '%s\n' "$importers" | grep -qxF "$dflt" \
    || bad "no-member-imports-dlsym: $dflt does not import _dlsym, so the default reaches nothing"
  awk '/\(undefined\)/ && $NF == "___recaulk_system_dlsym"' "$D/archive.nm" | grep -q . \
    || bad "no-member-imports-dlsym: no member calls ___recaulk_system_dlsym, so this test reads nothing"

  defs="$(awk '!/\(undefined\)/ && $NF == "___recaulk_system_dlsym"' "$D/archive.nm")"
  [ "$(printf '%s\n' "$defs" | grep -c .)" = 1 ] \
    || bad "default-is-weak: librecaulk.a defines ___recaulk_system_dlsym $(printf '%s\n' "$defs" | grep -c .) times (want once)"
  case "$(printf '%s\n' "$defs" | member)" in
    "$dflt") ;;
    *) bad "default-is-weak: ___recaulk_system_dlsym is defined in $(printf '%s\n' "$defs" | member | tr '\n' ' '), not $dflt" ;;
  esac
  printf '%s\n' "$defs" | grep -q ' weak ' || bad "default-is-weak: $dflt's ___recaulk_system_dlsym is not weak: $defs"
  printf '%s\n' "$defs" | grep -q 'private external' \
    || bad "default-is-weak: $dflt's ___recaulk_system_dlsym is not private external, so a consumer could export it: $defs"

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
  grep -qF '(undefined) external _dlsym (from libSystem)' "$D/plain.nm" \
    || bad "plain-link-unchanged: the program does not import _dlsym from libSystem"
  ! awk '!/\(undefined\)/ && $NF == "_dlsym"' "$D/plain.nm" | grep -q . \
    || bad "plain-link-unchanged: the program defines _dlsym"
  ! awk '$NF ~ /^___recaulk_dlsym_/' "$D/plain.nm" | grep -q . \
    || bad "plain-link-unchanged: the program carries a ___recaulk_dlsym_ symbol: $(awk '$NF ~ /^___recaulk_dlsym_/ { print $NF }' "$D/plain.nm" | tr '\n' ' ')"
  awk '!/\(undefined\)/ && $NF == "___recaulk_system_dlsym"' "$D/plain.nm" | grep -q . \
    || bad "plain-link-unchanged: the program does not carry the weak ___recaulk_system_dlsym its pselect calls"
  awk '!/\(undefined\)/ && $NF == "___recaulk_pselect"' "$D/plain.nm" | grep -q . \
    || bad "plain-link-unchanged: the program does not carry librecaulk.a's pselect, so this case reads nothing"
fi
[ "$fail" = 0 ] || exit 1
runtime_half
out="$("$(tbin plain)" 2>&1)" && rc=0 || rc=$?
[ "$rc" = 0 ] || { echo "FAIL: plain-link-unchanged: the pselect program exited $rc: $out"; exit 1; }
echo "dlsym-internal-rename OK"
