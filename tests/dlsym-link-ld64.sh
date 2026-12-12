#!/bin/sh
# platform: macOS-only -- links with 10.9's own /usr/bin/clang and ld64-241 and runs the result, all on a 10.9 box with the
#           Command Line Tools; not a guest runtime test, since a build host without ld64-241 cannot build its half
# spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md section 1 (revised 2026-12-09) -- tests/dlsym-link.sh's
#       links with 10.9's linker: no Recaulk dlsym without librecaulk-dlsym.a, a dlsym caller importing libSystem's;
#       with the archive (by path, either side of librecaulk.a, or -l) and the security activator, the program defines
#       dlsym and that group's back-fills. 10.9's linker adds no framework a member names unless it force-loads the
#       member, so the program names the group's frameworks, as README.md "How to use" says
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
compiling || { echo "dlsym-link-ld64: links and runs in one place, which this run phase is not"; exit 77; }
# platform: only 10.9's Command Line Tools ship ld64-241; a newer Mac's linker is another one
/usr/bin/ld -v 2>&1 | grep -q 'PROJECT:ld64-241\.' \
  || { echo "dlsym-link-ld64: needs 10.9's /usr/bin/clang and ld64-241, which this host lacks"; exit 77; }
D="$(mktemp -d "${TMPDIR:-/tmp}/dlsym-link-ld64.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }
A="$T/lib/librecaulk.a"
DA="$T/lib/librecaulk-dlsym.a"
activators() { awk '$NF ~ /^___recaulk_dlsym_/ && $NF != "___recaulk_dlsym_member" && !/\(undefined\)/ { print $NF }' "$1" | LC_ALL=C sort -u; }
defines() { awk -v s="$2" '!/\(undefined\)/ && $NF == s' "$1" | grep -q .; }
imports() { awk -v s="$2" '/\(undefined\)/ && $NF == s' "$1" | grep -q .; }
# platform: 10.9's env(1) has no -u, so the subshell drops SDKROOT: the link is a 10.9 user's, with the system's headers
sysld() { (unset SDKROOT; /usr/bin/clang -arch x86_64 -mmacosx-version-min=10.9 -Wall -Werror -Wno-deprecated-declarations \
  -isystem "$T/include/recaulk" "$@"); }

cat > "$D/empty.c" <<'X'
int main(void) { return 0; }
X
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
cat > "$D/caller.c" <<'X'
#include <dlfcn.h>
int main(void) { return dlsym(RTLD_DEFAULT, "recaulk_no_such_name") != 0; }
X
cat > "$D/reach.c" <<'X'
#include <dlfcn.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/select.h>
#include <time.h>
void *__recaulk_system_dlsym(void *, const char *);
int main(void) {
  struct timespec zero = {0, 0};
  fd_set r;
  void *security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY);
  void *mine = security ? dlsym(security, "SecTrustEvaluateWithError") : NULL;
  void *sys = security ? __recaulk_system_dlsym(security, "SecTrustEvaluateWithError") : NULL;
  FD_ZERO(&r);
  printf("override %p system %p\n", mine, sys);
  return !(security && mine && !sys && __recaulk_system_dlsym(RTLD_DEFAULT, "malloc") == (void *)malloc
           && pselect(0, &r, NULL, NULL, &zero, NULL) == 0);
}
X

for c in plain caller; do
  sysld "$D/$c.c" "$A" -o "$D/$c" || { echo "FAIL: not-opted-in: the $c program does not link"; exit 1; }
  nm -m "$D/$c" > "$D/$c.nm"
  ! defines "$D/$c.nm" _dlsym || bad "not-opted-in: the $c program defines _dlsym"
  [ -z "$(activators "$D/$c.nm")" ] || bad "not-opted-in: the $c program holds activators $(activators "$D/$c.nm" | tr '\n' ' ')"
  ! otool -l "$D/$c" | grep -q '__recaulk_dlsym' || bad "not-opted-in: the $c program has a __recaulk_dlsym section"
done
grep -qF '(undefined) external _dlsym (from libSystem)' "$D/caller.nm" \
  || bad "not-opted-in: the dlsym-calling program does not import _dlsym from libSystem"

fw="-framework Security -framework CoreFoundation"
for form in path after-librecaulk dash-l; do
  case "$form" in
    path) set -- "$DA" "$A" ;;
    after-librecaulk) set -- "$A" "$DA" ;;
    dash-l) set -- -L"$T/lib" -lrecaulk-dlsym "$A" ;;
  esac
  # shellcheck disable=SC2086
  sysld "$D/empty.c" -Wl,-u,___recaulk_dlsym_security "$@" $fw -o "$D/act-$form" \
    || { bad "security-activator ($form): 10.9's linker does not link it with $fw"; continue; }
  nm -m "$D/act-$form" > "$D/act-$form.nm"
  defines "$D/act-$form.nm" _dlsym || bad "security-activator ($form): the program does not define _dlsym"
  ! imports "$D/act-$form.nm" _dlsym || bad "security-activator ($form): the program imports _dlsym"
  defines "$D/act-$form.nm" _SecTrustEvaluateWithError \
    || bad "security-activator ($form): the program does not define _SecTrustEvaluateWithError"
  [ "$(activators "$D/act-$form.nm")" = ___recaulk_dlsym_security ] \
    || bad "security-activator ($form): the program holds activators '$(activators "$D/act-$form.nm" | tr '\n' ' ')'"
  otool -l "$D/act-$form" | grep -q 'sectname __recaulk_dlsym' || bad "security-activator ($form): no __recaulk_dlsym section"
done

# spec: src/dlsym/dlsym.c "Scope" -- a consumer dylib keeps the override to itself: it exports no dlsym, and a program
#       linked against it imports libSystem's
cat > "$D/lib.c" <<'X'
#include <dlfcn.h>
void *recaulk_dlsym_lib_lookup(void *h, const char *n) { return dlsym(h, n); }
X
cat > "$D/client.c" <<'X'
#include <dlfcn.h>
void *recaulk_dlsym_lib_lookup(void *, const char *);
int main(void) { return recaulk_dlsym_lib_lookup(RTLD_DEFAULT, "malloc") != dlsym(RTLD_DEFAULT, "malloc"); }
X
# shellcheck disable=SC2086
sysld -dynamiclib -install_name @rpath/liblookup.dylib "$D/lib.c" -Wl,-u,___recaulk_dlsym_security "$DA" "$A" $fw \
  -o "$D/liblookup.dylib" || { echo "FAIL: dylib-keeps-override: 10.9's linker does not link the dylib"; exit 1; }
nm -m "$D/liblookup.dylib" > "$D/dylib.nm"
defines "$D/dylib.nm" _dlsym || bad "dylib-keeps-override: the dylib does not define its own _dlsym"
! nm -gU "$D/liblookup.dylib" | awk '{ print $NF }' | grep -qx _dlsym || bad "dylib-keeps-override: the dylib exports _dlsym"
sysld "$D/client.c" "$D/liblookup.dylib" -o "$D/client" || { echo "FAIL: dylib-keeps-override: the client does not link"; exit 1; }
nm -m "$D/client" > "$D/client.nm"
grep -qF '(undefined) external _dlsym (from libSystem)' "$D/client.nm" \
  || bad "dylib-keeps-override: a program linked against the dylib does not import _dlsym from libSystem"

# spec: 2026-12-09-dlsym-backfills-design.md section 2 "Reaching the system's dlsym" -- either archive first; with
#       librecaulk.a first, its weak default loads before the strong definition, which must still win
# shellcheck disable=SC2086
sysld "$D/reach.c" -Wl,-u,___recaulk_dlsym_security "$DA" "$A" $fw -o "$D/reach" \
  || { echo "FAIL: strong-reaches-system: the reach program does not link with 10.9's linker"; exit 1; }
# shellcheck disable=SC2086
sysld "$D/reach.c" -Wl,-u,___recaulk_dlsym_security -Wl,-why_load "$A" "$DA" $fw -o "$D/reach-librecaulk-first" \
  > "$D/why.log" 2>&1 || { cat "$D/why.log"; echo "FAIL: strong-reaches-system: the librecaulk.a-first link fails"; exit 1; }
grep -q 'recaulk-system_dlsym_default\.o' "$D/why.log" \
  || bad "strong-reaches-system: with librecaulk.a first, the weak default did not load: $(cat "$D/why.log")"
grep -q 'recaulk-dlsym\.o' "$D/why.log" || bad "strong-reaches-system: with librecaulk.a first, recaulk-dlsym.o did not load"
check_loads "$D/plain" "$D/caller" "$D/act-path" "$D/reach" "$D/reach-librecaulk-first" || fail=1
[ "$fail" = 0 ] || exit 1
"$D/plain" || { echo "FAIL: not-opted-in: the pselect program failed"; exit 1; }
"$D/caller" || { echo "FAIL: not-opted-in: the dlsym-calling program failed"; exit 1; }
"$D/act-path" || { echo "FAIL: security-activator: the program failed"; exit 1; }
"$D/reach" || { echo "FAIL: strong-reaches-system: the override or the strong ___recaulk_system_dlsym answered wrongly"; exit 1; }
"$D/reach-librecaulk-first" \
  || { echo "FAIL: strong-reaches-system (librecaulk.a first): the weak default, not the strong definition, answered"; exit 1; }
echo "dlsym-link-ld64: ok"
