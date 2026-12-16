#!/bin/sh
# platform: host-agnostic -- runs one program on 10.9 (RECAULK_TEST_PHASE); links x86_64 programs against
#           librecaulk.a and librecaulk-dlsym.a with built.sh's CC and reads them and the archives with nm and otool
# spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md sections 1-2 (section 1 revised 2026-12-09) -- a link
#       naming librecaulk-dlsym.a and -Wl,-u,___recaulk_dlsym_<group> gets Recaulk's dlsym and that group's table,
#       and nothing of another group; a link not naming the archive gets none of them, even when it calls dlsym; the
#       tables hold exactly share/recaulk/dlsym-backfills.txt; librecaulk.a defines no dlsym and system-overrides.txt
#       lists none; the archive's strong ___recaulk_system_dlsym reaches libdyld's dlsym and never answers from a
#       table, so Recaulk's own lookups neither recurse nor meet a back-fill
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
D="$(mktemp -d "${TMPDIR:-/tmp}/dlsym-link.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }
L="$T/share/recaulk/dlsym-backfills.txt"
DA="$T/lib/librecaulk-dlsym.a"
# platform: in a linked program the activators, hidden in the archive, are non-external; either way nm names them
activators() { awk '$NF ~ /^___recaulk_dlsym_/ && $NF != "___recaulk_dlsym_member" && !/\(undefined\)/ { print $NF }' "$1" | LC_ALL=C sort -u; }
member() { awk '{ m = $1; sub(/^.*\.a:/, "", m); sub(/:$/, "", m); print m }'; }
defines() { awk -v s="$2" '!/\(undefined\)/ && $NF == s' "$1" | grep -q .; }
imports() { awk -v s="$2" '/\(undefined\)/ && $NF == s' "$1" | grep -q .; }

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

  # spec: 2026-12-09-dlsym-backfills-design.md section 1 (revised) -- only librecaulk-dlsym.a defines dlsym
  (cd "$T/lib" && "$NM" -m -A librecaulk.a) > "$D/archive.nm" || { echo "FAIL: $NM -m cannot read librecaulk.a"; exit 1; }
  ! defines "$D/archive.nm" _dlsym || bad "librecaulk-defines-no-dlsym: librecaulk.a defines _dlsym"
  ! grep -q ' _dlsym$' "$T/share/recaulk/system-overrides.txt" \
    || bad "dlsym-not-in-system-overrides: share/recaulk/system-overrides.txt lists _dlsym"

  # spec: 2026-12-09-dlsym-backfills-design.md section 3 "Published list" -- each group's table holds exactly its names
  groups="$(awk '$0 !~ /^#/ && NF { print $1 }' "$L" | LC_ALL=C sort -u)"
  [ -n "$groups" ] || bad "tables-match-list: $L names no group, so this test reads nothing"
  # spec: 2026-12-09-dlsym-backfills-design.md section 5 -- README.md shows every activator the build generates
  for g in $groups; do
    grep -qF "___recaulk_dlsym_$g" README.md || bad "readme-names-activators: README.md does not name ___recaulk_dlsym_$g"
  done
  (cd "$T/lib" && "$AR" -t librecaulk-dlsym.a) | grep -v '^__\.SYMDEF' | LC_ALL=C sort > "$D/members"
  { echo recaulk-dlsym.o; for g in $groups; do echo "dlsym-$g.o"; done; } | LC_ALL=C sort > "$D/members.want"
  cmp -s "$D/members" "$D/members.want" \
    || bad "tables-match-list: librecaulk-dlsym.a holds $(tr '\n' ' ' < "$D/members"), not $(tr '\n' ' ' < "$D/members.want")"
  mkdir "$D/groups"
  for g in $groups; do
    (cd "$D/groups" && "$AR" -x "$DA" "dlsym-$g.o") || { bad "tables-match-list: no dlsym-$g.o"; continue; }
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

  # spec: 2026-12-09-dlsym-backfills-design.md section 2 "Reaching the system's dlsym" -- the override member
  (cd "$T/lib" && "$NM" -m -A librecaulk-dlsym.a) > "$D/darchive.nm" || { echo "FAIL: $NM -m cannot read librecaulk-dlsym.a"; exit 1; }
  [ "$(awk '!/\(undefined\)/ && $NF == "_dlsym"' "$D/darchive.nm" | member)" = recaulk-dlsym.o ] \
    || bad "override-member: _dlsym is not defined once, by recaulk-dlsym.o"
  ! imports "$D/darchive.nm" _dlsym || bad "override-member: a member of librecaulk-dlsym.a imports _dlsym"
  imports "$D/darchive.nm" _NSLookupSymbolInImage \
    || bad "override-member: recaulk-dlsym.o does not import _NSLookupSymbolInImage, so it finds no system dlsym"
  awk '!/\(undefined\)/ && $NF == "_dlsym"' "$D/darchive.nm" | grep -q 'private external' \
    || bad "override-member: recaulk-dlsym.o's _dlsym is not private external, so a consumer dylib would export it"
  strong="$(awk '!/\(undefined\)/ && $NF == "___recaulk_system_dlsym"' "$D/darchive.nm")"
  [ "$(printf '%s\n' "$strong" | member)" = recaulk-dlsym.o ] \
    || bad "override-member: ___recaulk_system_dlsym is not defined once, by recaulk-dlsym.o: $strong"
  ! printf '%s\n' "$strong" | grep -q ' weak ' || bad "override-member: recaulk-dlsym.o's ___recaulk_system_dlsym is weak"
  printf '%s\n' "$strong" | grep -q 'private external' \
    || bad "override-member: recaulk-dlsym.o's ___recaulk_system_dlsym is not private external: $strong"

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
  link() { _o="$1"; shift; "$CC" $FLAGS -arch x86_64 -Wall -Werror -isystem "$T/include/recaulk" "$@" $ARCHIVE_LIBS -o "$_o"; }
  no_override() {  # WHAT NM-FILE OTOOL-L-FILE
    ! defines "$2" _dlsym || bad "$1: the program defines _dlsym"
    [ -z "$(activators "$2")" ] || bad "$1: the program holds activators $(activators "$2" | tr '\n' ' ')"
    ! grep -q '__recaulk_dlsym' "$3" || bad "$1: the program has a __recaulk_dlsym table section"
    ! grep -q '_recaulk_dlsym_' "$2" || bad "$1: the program names $(grep '_recaulk_dlsym_' "$2" | awk '{ print $NF }' | tr '\n' ' ')"
  }

  # spec: tests/dlsym-internal-rename.sh -- the plain link, through a member calling the system's dlsym
  link "$D/plain" "$D/plain.c" "$T/lib/librecaulk.a" || { echo "FAIL: no-activator-no-members: the pselect program does not link"; exit 1; }
  "$NM" -m "$D/plain" > "$D/plain.nm"; "$OTOOL" -l "$D/plain" > "$D/plain.l"
  no_override no-activator-no-members "$D/plain.nm" "$D/plain.l"

  # spec: 2026-12-09-dlsym-backfills-design.md section 1 (revised) -- a program calling dlsym that does not name
  #       librecaulk-dlsym.a imports libSystem's, as on main
  link "$D/caller" "$D/caller.c" "$T/lib/librecaulk.a" || { echo "FAIL: dlsym-caller-not-opted-in: the program does not link"; exit 1; }
  "$NM" -m "$D/caller" > "$D/caller.nm"; "$OTOOL" -l "$D/caller" > "$D/caller.l"
  no_override dlsym-caller-not-opted-in "$D/caller.nm" "$D/caller.l"
  grep -qF '(undefined) external _dlsym (from libSystem)' "$D/caller.nm" \
    || bad "dlsym-caller-not-opted-in: the program does not import _dlsym from libSystem"

  # spec: 2026-12-09-dlsym-backfills-design.md section 1 (revised) -- naming the archive without an activator: the
  #       override, no table, so its answers are the system's
  link "$D/caller-archive" "$D/caller.c" "$DA" "$T/lib/librecaulk.a" \
    || { echo "FAIL: archive-no-activator: the dlsym-calling program does not link"; exit 1; }
  "$NM" -m "$D/caller-archive" > "$D/caller-archive.nm"
  defines "$D/caller-archive.nm" _dlsym || bad "archive-no-activator: the program does not define _dlsym"
  ! "$OTOOL" -l "$D/caller-archive" | grep -q '__recaulk_dlsym' || bad "archive-no-activator: the program has a table section"
  [ -z "$(activators "$D/caller-archive.nm")" ] || bad "archive-no-activator: the program holds activators"

  # spec: src/dlsym/dlsym.c "Scope" -- a consumer dylib linking the archive and an activator keeps the override to
  #       itself: it exports no dlsym, and a program linked against it imports libSystem's
  cat > "$D/lib.c" <<'X'
#include <dlfcn.h>
void *recaulk_dlsym_lib_lookup(void *h, const char *n) { return dlsym(h, n); }
X
  cat > "$D/client.c" <<'X'
#include <dlfcn.h>
void *recaulk_dlsym_lib_lookup(void *, const char *);
int main(void) { return recaulk_dlsym_lib_lookup(RTLD_DEFAULT, "malloc") != dlsym(RTLD_DEFAULT, "malloc"); }
X
  link "$D/liblookup.dylib" -dynamiclib -install_name @rpath/liblookup.dylib "$D/lib.c" \
    -Wl,-u,___recaulk_dlsym_security -framework Security "$DA" "$T/lib/librecaulk.a" \
    || { echo "FAIL: dylib-keeps-override: the dylib does not link"; exit 1; }
  "$NM" -m "$D/liblookup.dylib" > "$D/dylib.nm"
  defines "$D/dylib.nm" _dlsym || bad "dylib-keeps-override: the dylib does not define its own _dlsym"
  ! "$NM" -gU "$D/liblookup.dylib" | awk '{ print $NF }' | grep -qx _dlsym || bad "dylib-keeps-override: the dylib exports _dlsym"
  link "$D/client" "$D/client.c" "$D/liblookup.dylib" || { echo "FAIL: dylib-keeps-override: the client does not link"; exit 1; }
  "$NM" -m "$D/client" > "$D/client.nm"
  grep -qF '(undefined) external _dlsym (from libSystem)' "$D/client.nm" \
    || bad "dylib-keeps-override: a program linked against the dylib does not import _dlsym from libSystem: $(grep '_dlsym$' "$D/client.nm")"

  for g in $groups; do
    # platform: 10.9's linker (a plain build's) adds no framework an archive member names, so the link names the group's
    case "$g" in corefoundation) fw="-framework CoreFoundation" ;; security) fw="-framework Security" ;;
      coreservices) fw="-framework CoreServices" ;; coregraphics) fw="-framework CoreGraphics" ;;
      corevideo) fw="-framework CoreVideo -framework CoreFoundation" ;; *) fw= ;; esac
    # spec: 2026-12-09-dlsym-backfills-design.md section 1 (revised) -- the archive by path or -l, before or after
    #       librecaulk.a, with or without dead stripping
    for form in path path-dead-strip after-librecaulk dash-l; do
      case "$form" in
        path) set -- "$DA" "$T/lib/librecaulk.a" ;;
        path-dead-strip) set -- "$DA" "$T/lib/librecaulk.a" -Wl,-dead_strip ;;
        after-librecaulk) set -- "$T/lib/librecaulk.a" "$DA" ;;
        dash-l) set -- -L"$T/lib" -lrecaulk-dlsym "$T/lib/librecaulk.a" ;;
      esac
      [ "$g" = security ] || [ "$form" = path ] || [ "$form" = path-dead-strip ] || continue
      p="$D/act-$g-$form"; what="$g-activator ($form)"
      # shellcheck disable=SC2086
      link "$p" "$D/empty.c" -Wl,-u,___recaulk_dlsym_"$g" $fw "$@" \
        || { bad "$what: a program naming librecaulk-dlsym.a and -Wl,-u,___recaulk_dlsym_$g does not link"; continue; }
      "$NM" -m "$p" > "$p.nm"
      # platform: -dead_strip drops the override from a program that never calls dlsym; its table stays (no_dead_strip)
      [ "$form" = path-dead-strip ] || defines "$p.nm" _dlsym || bad "$what: the program does not define _dlsym"
      ! imports "$p.nm" _dlsym || bad "$what: the program imports _dlsym"
      [ "$(activators "$p.nm")" = "___recaulk_dlsym_$g" ] \
        || bad "$what: the program holds activators '$(activators "$p.nm" | tr '\n' ' ')', not ___recaulk_dlsym_$g alone"
      sed -n 's/^.* _recaulk_dlsym_name_\(.*\)$/\1/p' "$p.nm" | LC_ALL=C sort > "$p.names"
      cmp -s "$p.names" "$D/groups/$g.list" || bad "$what: the program's table names are not $g's alone"
      # spec: 2026-12-09-dlsym-backfills-design.md section 3 "What each table entry points at" -- the program's own
      for s in $(awk '/\(undefined\)/ && $NF != "___recaulk_dlsym_member" { print $NF }' "$D/groups/$g.nm"); do
        defines "$p.nm" "$s" || bad "$what: the program does not define $s, which $g's table holds"
      done
      sz="$("$OTOOL" -l "$p" | awk '/sectname __recaulk_dlsym/ { f = 1 } f && $1 == "size" { print $2; exit }')"
      [ "$((sz))" = "$((16 * $(grep -c . "$D/groups/$g.list")))" ] \
        || bad "$what: the program's __recaulk_dlsym section is ${sz:-absent}, not 16 bytes per $g name"
    done
  done
  grep -q '^security SecTrustEvaluateWithError$' "$L" && defines "$D/act-security-path.nm" _SecTrustEvaluateWithError \
    || bad "security-activator: the program does not define _SecTrustEvaluateWithError"
  # platform: the empty program names no lookup function itself, so its import is librecaulk-dlsym.a's
  grep -Eq '\(undefined\) (weak )?external _NSLookupSymbolInImage \(from libSystem\)' "$D/act-security-path.nm" \
    || bad "strong-reaches-system: the security-activated program does not import NSLookupSymbolInImage from libSystem"

  # spec: 2026-12-09-dlsym-backfills-design.md section 2 "Reaching the system's dlsym" -- a security-activated program
  #       that also takes librecaulk.a's weak default (pselect's internal lookup): the strong definition wins, so
  #       ___recaulk_system_dlsym does not answer from the table (the default, whose dlsym binds to the override,
  #       would), and it reaches libdyld's dlsym, not the program's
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
  /* platform: the program exports its back-fills, so RTLD_DEFAULT finds them without the table; Security's own
     handle on 10.9 does not */
  void *security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY);
  void *libdyld = dlopen("/usr/lib/system/libdyld.dylib", RTLD_LAZY | RTLD_NOLOAD);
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
  check(sys == NULL, "strong-system-dlsym-skips-table");
  check(__recaulk_system_dlsym(RTLD_DEFAULT, "malloc") == (void *)malloc, "system-dlsym-finds-malloc");
  check(real != NULL && real == anchor && real != (void *)dlsym, "system-dlsym-is-libdyld's");
  check(real && dladdr(real, &info) && info.dli_fname && strstr(info.dli_fname, "/libdyld.dylib"), "libdyld-owns-it");
  check(pselect(0, &r, NULL, NULL, &zero, NULL) == 0, "internal-lookup-returns");
  return fails != 0;
}
X
  # spec: 2026-12-09-dlsym-backfills-design.md section 2 "Reaching the system's dlsym" -- either archive first; with
  #       librecaulk.a first, its weak default loads before the strong definition, which must still win
  link "$(tbin reach-dlsym-first)" "$D/reach.c" -Wl,-u,___recaulk_dlsym_security -framework Security \
    -Wno-deprecated-declarations "$DA" "$T/lib/librecaulk.a" \
    || { echo "FAIL: strong-reaches-system: the reach program does not link"; exit 1; }
  link "$(tbin reach-librecaulk-first)" "$D/reach.c" -Wl,-u,___recaulk_dlsym_security -framework Security \
    -Wno-deprecated-declarations -Wl,-why_load "$T/lib/librecaulk.a" "$DA" > "$D/why.log" 2>&1 \
    || { cat "$D/why.log"; echo "FAIL: strong-reaches-system: the librecaulk.a-first reach program does not link"; exit 1; }
  grep -q 'recaulk-system_dlsym_default\.o' "$D/why.log" \
    || bad "strong-reaches-system: with librecaulk.a first, the weak default did not load, so the collision is not exercised: $(cat "$D/why.log")"
  grep -q 'recaulk-dlsym\.o' "$D/why.log" || bad "strong-reaches-system: with librecaulk.a first, recaulk-dlsym.o did not load"
  for r in reach-dlsym-first reach-librecaulk-first; do
    check_loads "$(tbin "$r")" || fail=1
    "$NM" -m "$(tbin "$r")" > "$D/$r.nm"
    [ "$(awk '!/\(undefined\)/ && $NF == "___recaulk_system_dlsym"' "$D/$r.nm" | grep -c .)" = 1 ] \
      || bad "strong-reaches-system ($r): the program does not define ___recaulk_system_dlsym exactly once"
    defines "$D/$r.nm" ___recaulk_pselect \
      || bad "strong-reaches-system ($r): the program does not carry librecaulk.a's pselect, so the weak default is not in play"
  done
fi
[ "$fail" = 0 ] || exit 1
runtime_half
for r in reach-dlsym-first reach-librecaulk-first; do
  out="$("$(tbin "$r")" 2>&1)" && rc=0 || rc=$?
  printf '%s: %s\n' "$r" "$out"
  printf '%s\n' "$out" | grep -qx 'ok strong-system-dlsym-skips-table' \
    || { echo "FAIL: strong-reaches-system ($r): the strong ___recaulk_system_dlsym did not win"; exit 1; }
  [ "$rc" = 0 ] || { echo "FAIL: strong-reaches-system ($r): the reach program exited $rc"; exit 1; }
done
echo "dlsym-link OK"
