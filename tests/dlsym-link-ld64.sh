#!/bin/sh
# platform: macOS-only -- links with 10.9's own /usr/bin/clang and ld64-241 and runs the result, all on a 10.9 box with the
#           Command Line Tools; not a guest runtime test, since a build host without ld64-241 cannot build its half
# spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md section 1 "Link order" -- tests/dlsym-link.sh's
#       security-activator and no-activator links, with 10.9's linker: it adds no framework a member names unless it
#       force-loads the member, so the program names the group's frameworks, as README.md "How to use" says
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
activators() { awk '$NF ~ /^___recaulk_dlsym_/ && $NF != "___recaulk_dlsym_member" && !/\(undefined\)/ { print $NF }' "$1" | LC_ALL=C sort -u; }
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
cat > "$D/reach.c" <<'X'
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
void *__recaulk_system_dlsym(void *, const char *);
int main(void) {
  /* platform: the program exports its back-fills, so RTLD_DEFAULT finds them without the table; Security's own
     handle on 10.9 does not */
  void *security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY);
  void *mine = security ? dlsym(security, "SecTrustEvaluateWithError") : NULL;
  void *sys = security ? __recaulk_system_dlsym(security, "SecTrustEvaluateWithError") : NULL;
  printf("override %p system %p\n", mine, sys);
  return !(security && mine && !sys && __recaulk_system_dlsym(RTLD_DEFAULT, "malloc") == (void *)malloc);
}
X

sysld "$D/plain.c" "$T/lib/librecaulk.a" -o "$D/plain" || { echo "FAIL: no-activator-no-members: the pselect program does not link"; exit 1; }
nm -m "$D/plain" > "$D/plain.nm"
! awk '!/\(undefined\)/ && $NF == "_dlsym"' "$D/plain.nm" | grep -q . || bad "no-activator-no-members: the program defines _dlsym"
[ -z "$(activators "$D/plain.nm")" ] || bad "no-activator-no-members: the program holds activators $(activators "$D/plain.nm" | tr '\n' ' ')"
! otool -l "$D/plain" | grep -q '__recaulk_dlsym' || bad "no-activator-no-members: the program has a __recaulk_dlsym section"

fw="-framework Security -framework CoreFoundation"
# shellcheck disable=SC2086
sysld "$D/empty.c" -Wl,-u,___recaulk_dlsym_security "$T/lib/librecaulk.a" $fw -o "$D/act" \
  || { echo "FAIL: security-activator: 10.9's linker does not link -Wl,-u,___recaulk_dlsym_security with $fw"; exit 1; }
nm -m "$D/act" > "$D/act.nm"
awk '!/\(undefined\)/ && $NF == "_dlsym"' "$D/act.nm" | grep -q . || bad "security-activator: the program does not define _dlsym"
! awk '/\(undefined\)/ && $NF == "_dlsym"' "$D/act.nm" | grep -q . || bad "security-activator: the program imports _dlsym"
awk '!/\(undefined\)/ && $NF == "_SecTrustEvaluateWithError"' "$D/act.nm" | grep -q . \
  || bad "security-activator: the program does not define _SecTrustEvaluateWithError"
[ "$(activators "$D/act.nm")" = ___recaulk_dlsym_security ] \
  || bad "security-activator: the program holds activators '$(activators "$D/act.nm" | tr '\n' ' ')', not ___recaulk_dlsym_security alone"
otool -l "$D/act" | grep -q 'sectname __recaulk_dlsym' || bad "security-activator: the program has no __recaulk_dlsym section"

# shellcheck disable=SC2086
sysld "$D/reach.c" -Wl,-u,___recaulk_dlsym_security "$T/lib/librecaulk.a" $fw -o "$D/reach" \
  || { echo "FAIL: strong-reaches-system: the reach program does not link with 10.9's linker"; exit 1; }
check_loads "$D/plain" "$D/act" "$D/reach" || fail=1
[ "$fail" = 0 ] || exit 1
"$D/plain" || { echo "FAIL: no-activator-no-members: the pselect program failed"; exit 1; }
"$D/act" || { echo "FAIL: security-activator: the program failed"; exit 1; }
"$D/reach" || { echo "FAIL: strong-reaches-system: the override or ___recaulk_system_dlsym answered wrongly"; exit 1; }
echo "dlsym-link-ld64: ok"
