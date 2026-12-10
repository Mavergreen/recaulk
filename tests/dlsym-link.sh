#!/bin/sh
# platform: host-agnostic -- links x86_64 programs against librecaulk.a with built.sh's CC and reads them and the
#           archive with nm and otool; runs one on 10.9 (RECAULK_TEST_PHASE)
# spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md sections 1-2 -- -Wl,-u,___recaulk_dlsym_<group> links
#       that group's member, its table and the dlsym override, and nothing of another group; a link naming no
#       activator gets none of them; the tables hold exactly share/recaulk/dlsym-backfills.txt; dlsym is a system
#       override; the override reaches libdyld's dlsym through ___recaulk_system_dlsym, which never answers from a
#       table, so Recaulk's own lookups neither recurse nor meet a back-fill
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
D="$(mktemp -d "${TMPDIR:-/tmp}/dlsym-link.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }
L="$T/share/recaulk/dlsym-backfills.txt"
all_groups="system corefoundation security coreservices coregraphics"
# platform: in a linked program the activators, hidden in librecaulk.a, are non-external; either way nm names them
activators() { awk '$NF ~ /^___recaulk_dlsym_/ && $NF != "___recaulk_dlsym_member" && !/\(undefined\)/ { print $NF }' "$1" | LC_ALL=C sort -u; }

if compiling; then
  # spec: build/dlsym-groups.sh header -- a name the declarations give no header fails the generator, naming it
  printf 'security SecTrustEvaluateWithError\nsecurity recaulk_no_such_declared_name\n' > "$D/fixture-list"
  printf 'SecTrustEvaluateWithError Security/Security.h\nrecaulk_no_such_declared_name - a stub\n' > "$D/fixture-decl"
  if sh build/dlsym-groups.sh "$D/fixture-list" "$D/fixture-decl" "$D/fixture-out" > "$D/fixture.log" 2>&1; then
    bad "missing-name-fails-build: build/dlsym-groups.sh exited 0 for a name with no declaring header"
  fi
  grep -q recaulk_no_such_declared_name "$D/fixture.log" \
    || bad "missing-name-fails-build: build/dlsym-groups.sh did not name the undeclared name: $(cat "$D/fixture.log")"
  printf 'security SecTrustEvaluateWithError\n' > "$D/fixture-list"
  sh build/dlsym-groups.sh "$D/fixture-list" "$D/fixture-decl" "$D/fixture-out" > /dev/null \
    || bad "missing-name-fails-build: control: build/dlsym-groups.sh fails on a declared name"

  # spec: 2026-12-09-dlsym-backfills-design.md section 1 "Link order" -- dlsym binds before libSystem's only as the other system overrides do
  grep -q ' _dlsym$' "$T/share/recaulk/system-overrides.txt" \
    || bad "dlsym-in-system-overrides: share/recaulk/system-overrides.txt has no line ending ' _dlsym'"

  # spec: 2026-12-09-dlsym-backfills-design.md section 3 "Published list" -- each group's compiled table holds exactly the list's names for it
  groups="$(awk '$0 !~ /^#/ && NF { print $1 }' "$L" | LC_ALL=C sort -u)"
  [ -n "$groups" ] || bad "tables-match-list: $L names no group, so this test reads nothing"
  (cd "$T/lib" && "$AR" -t librecaulk.a) | sed -n 's/^dlsym-\(.*\)\.o$/\1/p' | LC_ALL=C sort > "$D/members"
  [ "$(cat "$D/members")" = "$groups" ] \
    || bad "tables-match-list: librecaulk.a's group members ($(tr '\n' ' ' < "$D/members")) are not the list's groups ($(echo $groups))"
  mkdir "$D/groups"
  for g in $groups; do
    (cd "$D/groups" && "$AR" -x "$T/lib/librecaulk.a" "dlsym-$g.o") || { bad "tables-match-list: no dlsym-$g.o"; continue; }
    "$NM" -m "$D/groups/dlsym-$g.o" > "$D/groups/$g.nm"
    sed -n 's/^.* _recaulk_dlsym_name_\(.*\)$/\1/p' "$D/groups/$g.nm" | LC_ALL=C sort > "$D/groups/$g.table"
    awk -v g="$g" '$1 == g { print $2 }' "$L" | LC_ALL=C sort > "$D/groups/$g.list"
    cmp -s "$D/groups/$g.table" "$D/groups/$g.list" \
      || bad "tables-match-list: dlsym-$g.o's table and $L differ for $g: $(diff "$D/groups/$g.list" "$D/groups/$g.table" | grep '^[<>]' | tr '\n' ' ')"
    [ "$(activators "$D/groups/$g.nm")" = "___recaulk_dlsym_$g" ] \
      || bad "tables-match-list: dlsym-$g.o defines activators '$(activators "$D/groups/$g.nm" | tr '\n' ' ')', not ___recaulk_dlsym_$g"
    grep -q 'private external ___recaulk_dlsym_'"$g"'$' "$D/groups/$g.nm" \
      || bad "tables-match-list: dlsym-$g.o's activator is not private external, so a consumer could export it"
    # spec: build/dlsym-groups.sh header -- no entry points at a header's static inline copy
    ! grep -q '(__TEXT,__text)' "$D/groups/$g.nm" \
      || bad "tables-match-list: dlsym-$g.o holds code, a header's inline copy: $(grep '(__TEXT,__text)' "$D/groups/$g.nm" | awk '{ print $NF }' | tr '\n' ' ')"
    grep -q '(undefined) external ___recaulk_dlsym_member$' "$D/groups/$g.nm" \
      || bad "tables-match-list: dlsym-$g.o does not refer to ___recaulk_dlsym_member, so its activator links no dlsym"
  done

  # spec: 2026-12-09-dlsym-backfills-design.md section 2 -- the override and the system's dlsym each defined once, by their own members
  (cd "$T/lib" && "$NM" -m -A librecaulk.a) > "$D/archive.nm" || { echo "FAIL: $NM -m cannot read librecaulk.a"; exit 1; }
  member() { awk '{ m = $1; sub(/^.*\.a:/, "", m); sub(/:$/, "", m); print m }'; }
  [ "$(awk '!/\(undefined\)/ && $NF == "_dlsym"' "$D/archive.nm" | member)" = recaulk-dlsym.o ] \
    || bad "override-member: _dlsym is not defined once, by recaulk-dlsym.o"
  ! awk '/\(undefined\)/ && $NF == "_dlsym"' "$D/archive.nm" | grep -q . \
    || bad "override-member: a member imports _dlsym: $(awk '/\(undefined\)/ && $NF == "_dlsym"' "$D/archive.nm" | member | tr '\n' ' ')"
  awk '/\(undefined\)/ && $NF == "___recaulk_system_dlsym"' "$D/archive.nm" | member | grep -qxF recaulk-dlsym.o \
    || bad "override-member: recaulk-dlsym.o does not call the system's dlsym through ___recaulk_system_dlsym"

  # spec: tests/dlsym-internal-rename.sh -- the plain link: it uses a member calling the system's dlsym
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
  cat > "$D/empty.c" <<'X'
int main(void) { return 0; }
X
  cat > "$D/caller.c" <<'X'
#include <dlfcn.h>
int main(void) { return dlsym(RTLD_DEFAULT, "SecTrustEvaluateWithError") != 0; }
X
  # shellcheck disable=SC2086
  link() { _o="$1"; shift; "$CC" $FLAGS -arch x86_64 -Wall -Werror -isystem "$T/include/recaulk" "$@" "$T/lib/librecaulk.a" $ARCHIVE_LIBS -o "$_o"; }
  link "$D/plain" "$D/plain.c" || { echo "FAIL: no-activator-no-members: the pselect program does not link"; exit 1; }
  "$NM" -m "$D/plain" > "$D/plain.nm"
  "$OTOOL" -l "$D/plain" > "$D/plain.l"
  ! awk '!/\(undefined\)/ && $NF == "_dlsym"' "$D/plain.nm" | grep -q . || bad "no-activator-no-members: the program defines _dlsym"
  [ -z "$(activators "$D/plain.nm")" ] || bad "no-activator-no-members: the program holds activators $(activators "$D/plain.nm" | tr '\n' ' ')"
  ! grep -q '__recaulk_dlsym' "$D/plain.l" || bad "no-activator-no-members: the program has a __recaulk_dlsym table section"
  ! grep -q '_recaulk_dlsym_' "$D/plain.nm" || bad "no-activator-no-members: the program names $(grep '_recaulk_dlsym_' "$D/plain.nm" | awk '{ print $NF }' | tr '\n' ' ')"

  # spec: 2026-12-09-dlsym-backfills-design.md section 1 "Link order" -- a program calling dlsym takes Recaulk's as it takes any system override, but no
  #       table and no group: its dlsym answers only what the system's does
  link "$D/caller" "$D/caller.c" || { echo "FAIL: dlsym-caller-no-activator: the dlsym-calling program does not link"; exit 1; }
  "$NM" -m "$D/caller" > "$D/caller.nm"
  [ -z "$(activators "$D/caller.nm")" ] || bad "dlsym-caller-no-activator: the program holds activators $(activators "$D/caller.nm" | tr '\n' ' ')"
  ! "$OTOOL" -l "$D/caller" | grep -q '__recaulk_dlsym' || bad "dlsym-caller-no-activator: the program has a table section"

  for g in $groups; do
    # platform: 10.9's linker (a plain build's) adds no framework an archive member names, so the link names the group's
    case "$g" in corefoundation) fw="-framework CoreFoundation" ;; security) fw="-framework Security" ;;
      coreservices) fw="-framework CoreServices" ;; coregraphics) fw="-framework CoreGraphics" ;; *) fw= ;; esac
    for strip in "" -Wl,-dead_strip; do
      p="$D/act-$g${strip:+-strip}"
      link "$p" "$D/empty.c" -Wl,-u,___recaulk_dlsym_"$g" $strip $fw \
        || { bad "$g-activator: a program naming -Wl,-u,___recaulk_dlsym_$g $strip does not link"; continue; }
      "$NM" -m "$p" > "$p.nm"
      what="$g-activator${strip:+ ($strip)}"
      # platform: -dead_strip drops the override from a program that never calls dlsym; its table stays (no_dead_strip)
      [ -n "$strip" ] || awk '!/\(undefined\)/ && $NF == "_dlsym"' "$p.nm" | grep -q . || bad "$what: the program does not define _dlsym"
      ! awk '/\(undefined\)/ && $NF == "_dlsym"' "$p.nm" | grep -q . || bad "$what: the program imports _dlsym"
      [ "$(activators "$p.nm")" = "___recaulk_dlsym_$g" ] \
        || bad "$what: the program holds activators '$(activators "$p.nm" | tr '\n' ' ')', not ___recaulk_dlsym_$g alone"
      sed -n 's/^.* _recaulk_dlsym_name_\(.*\)$/\1/p' "$p.nm" | LC_ALL=C sort > "$p.names"
      cmp -s "$p.names" "$D/groups/$g.list" || bad "$what: the program's table names are not $g's alone"
      # spec: 2026-12-09-dlsym-backfills-design.md section 3 "What each table entry points at" -- every back-fill the table refers to is the program's own
      for s in $(awk '/\(undefined\)/ && $NF != "___recaulk_dlsym_member" { print $NF }' "$D/groups/$g.nm"); do
        awk -v s="$s" '!/\(undefined\)/ && $NF == s' "$p.nm" | grep -q . || bad "$what: the program does not define $s, which $g's table holds"
      done
      sz="$("$OTOOL" -l "$p" | awk '/sectname __recaulk_dlsym/ { f = 1 } f && $1 == "size" { print $2; exit }')"
      [ "$((sz))" = "$((16 * $(grep -c . "$D/groups/$g.list")))" ] \
        || bad "$what: the program's __recaulk_dlsym section is ${sz:-absent}, not 16 bytes per $g name"
    done
  done
  grep -q '^security SecTrustEvaluateWithError$' "$L" \
    && awk '!/\(undefined\)/ && $NF == "_SecTrustEvaluateWithError"' "$D/act-security.nm" | grep -q . \
    || bad "security-activator: the program does not define _SecTrustEvaluateWithError"

  # spec: 2026-12-09-dlsym-backfills-design.md section 2 "Reaching the system's dlsym" -- a security-activated program that also takes Recaulk's own
  #       internal lookups (pselect's): the override answers from the table; ___recaulk_system_dlsym does not, and finds
  #       libdyld's dlsym, not the program's
  cat > "$D/reach.c" <<'X'
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/select.h>
#include <time.h>
void *__recaulk_system_dlsym(void *, const char *);
static int fails;
static void check(int ok, const char *what) { printf("%s %s\n", ok ? "ok" : "FAIL", what); fails += !ok; }
int main(void) {
  struct timespec zero = {0, 0};
  fd_set r;
  Dl_info info;
  void *libdyld = dlopen("/usr/lib/system/libdyld.dylib", RTLD_LAZY | RTLD_NOLOAD);
  /* platform: the program exports its back-fills, so RTLD_DEFAULT finds them without the table; Security's own
     handle on 10.9 does not */
  void *security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY);
  void *mine = security ? dlsym(security, "SecTrustEvaluateWithError") : NULL;
  void *sys = security ? __recaulk_system_dlsym(security, "SecTrustEvaluateWithError") : NULL;
  void *real = libdyld ? __recaulk_system_dlsym(libdyld, "dlsym") : NULL;
  void *anchor = NULL;
  if (dladdr((const void *)&NSLookupSymbolInImage, &info)) {
    NSSymbol s = NSLookupSymbolInImage((const struct mach_header *)info.dli_fbase, "_dlsym",
        NSLOOKUPSYMBOLINIMAGE_OPTION_RETURN_ON_ERROR);
    anchor = s ? NSAddressOfSymbol(s) : NULL;
  }
  FD_ZERO(&r);
  check(security && mine != NULL, "override-answers-from-table");
  check(sys == NULL, "system-dlsym-skips-table");
  check(__recaulk_system_dlsym(RTLD_DEFAULT, "malloc") == (void *)malloc, "system-dlsym-finds-malloc");
  check(real != NULL && real == anchor && real != (void *)dlsym, "system-dlsym-is-libdyld's");
  check(real && dladdr(real, &info) && info.dli_fname && strstr(info.dli_fname, "/libdyld.dylib"), "libdyld-owns-it");
  check(pselect(0, &r, NULL, NULL, &zero, NULL) == 0, "internal-lookup-returns");
  return fails != 0;
}
X
  link "$(tbin reach)" "$D/reach.c" -Wl,-u,___recaulk_dlsym_security -framework Security -Wno-deprecated-declarations \
    || { echo "FAIL: strong-reaches-system: the reach program does not link"; exit 1; }
  check_loads "$(tbin reach)" || fail=1
  "$NM" -m "$(tbin reach)" > "$D/reach.nm"
  [ "$(awk '!/\(undefined\)/ && $NF == "___recaulk_system_dlsym"' "$D/reach.nm" | grep -c .)" = 1 ] \
    || bad "strong-reaches-system: the reach program does not define ___recaulk_system_dlsym exactly once"
  # platform: the empty program names no lookup function itself, so its import is librecaulk.a's
  grep -q '(undefined) external _NSLookupSymbolInImage (from libSystem)' "$D/act-security.nm" \
    || bad "strong-reaches-system: the security-activated program does not import NSLookupSymbolInImage from libSystem"
fi
[ "$fail" = 0 ] || exit 1
runtime_half
out="$("$(tbin reach)" 2>&1)" && rc=0 || rc=$?
printf '%s\n' "$out"
[ "$rc" = 0 ] || { echo "FAIL: strong-reaches-system: the reach program exited $rc"; exit 1; }
echo "dlsym-link OK"
