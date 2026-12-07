#!/bin/sh
# platform: host-agnostic -- links against the 10.9 SDK
# spec: README.md "How to use" -- every ___recaulk_ name a static archive Recaulk ships defines is a private
#       external, so a consumer's dylib or program that links the archives exports none of Recaulk's internal names
#       (avxemu's libavxemu.dylib exported 14 of them, and 99 family binaries carried some, 2026-12-07)
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
d="$(mktemp -d "${TMPDIR:-/tmp}/internal-names.XXXXXX")"
trap 'rm -rf "$d"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }

# spec: README.md "How to use" -- every archive the tree ships, so one added later is held to the same rule
#       without this test naming it
# platform: nm heads each member's symbols with the archive's path, and one holding a space would split its fields,
#           so it reads each archive from the archive's own directory
(cd "$T" && find lib -name '*.a' -type f) | LC_ALL=C sort > "$d/archives"
[ -s "$d/archives" ] || bad "no static archive under $T/lib, so this test proves nothing"
grep -qx lib/librecaulk.a "$d/archives" || bad "librecaulk.a is not among the archives checked"
while IFS= read -r a; do
  (cd "$T/$(dirname "$a")" && "$NM" -m "$(basename "$a")") > "$d/nm" || exit 1
  grep -q 'private external ___recaulk_' "$d/nm" || [ "$(basename "$a")" = librecaulk-cxxabi-exports.a ] \
    || bad "$a defines no hidden ___recaulk_ name, so this test reads it wrongly"
  leaked="$(awk '/ external ___recaulk_/ && !/private external/ && !/non-external/ && !/\(undefined\)/ { print $NF }' "$d/nm" \
    | LC_ALL=C sort -u | tr '\n' ' ')"
  [ -z "$leaked" ] || bad "$a exports Recaulk's internal names: $leaked"
done < "$d/archives"

# spec: README.md "How to use" -- the effect a consumer sees: a dylib that calls fixed and back-filled functions,
#       linked with the archive as clang22 links it, holds Recaulk's internal names and exports none of them
cat > "$d/lib.c" <<'C'
#include <math.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>
double lib_fma(double a, double b, double c) { return fma(a, b, c); }
int lib_close(int fd) { return close(fd); }
int lib_now(void) { struct timespec ts; return clock_gettime(CLOCK_MONOTONIC, &ts); }
int lib_temp(char *path) { return mkostemps(path, 4, 0); }
C
"$CC" $FLAGS -arch x86_64 -Wall -Werror -isystem "$T/include/recaulk" -dynamiclib "$d/lib.c" "$T/lib/librecaulk.a" \
  $ARCHIVE_LIBS -o "$d/lib.dylib"
"$NM" -m "$d/lib.dylib" > "$d/dylib.nm"
grep -q ' ___recaulk_fma$' "$d/dylib.nm" \
  || bad "control: the dylib holds no ___recaulk_fma, so its exports prove nothing"
leaked="$("$NM" -gU "$d/lib.dylib" | awk 'NF >= 3 && $NF ~ /^___recaulk_/ { print $NF }' | tr '\n' ' ')"
[ -z "$leaked" ] || bad "a dylib linked with librecaulk.a exports Recaulk's internal names: $leaked"
"$NM" -gU "$d/lib.dylib" | grep -q ' _lib_fma$' || bad "the dylib does not export its own _lib_fma"
[ "$fail" = 0 ] && echo "internal-names-hidden: every ___recaulk_ name is hidden in $(wc -l < "$d/archives" | tr -d ' ') archive(s), and a linked dylib exports none"
exit $fail
