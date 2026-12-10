#!/bin/sh
# platform: host-agnostic -- the fixture cases run a fake nm; real-list needs a build and SKIPs (77) without one
# spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md section 3 -- build/dlsym-backfills.sh prints the opt-in
#       set of dlsym back-fills, "<group> <name>" per line: the declared names, less C++, ABI-only, image-local and
#       system-exported ones, each in the group of the frameworks its member needs; a name the archive lacks fails
set -eu
cd "$(dirname "$0")/.."
R="$PWD"
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/dlsym-backfills-list.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
G="$R/build/dlsym-backfills.sh"
mkdir -p "$D/lo" "$D/lib"
: > "$D/lib/librecaulk.a"

cat > "$D/decl" <<'X'
# comment
foo stdlib.h
bar - emitted by clang
baz cxx.h c++ ns::baz
loc string.h
sys time.h
secf Security/SecTrust.h
cfonly CoreFoundation/CFString.h
plain stdlib.h
X
printf '# comment\n_loc a reason\n' > "$D/imgl"
printf '# comment\nrecaulk-sys.o _sys\n' > "$D/sysov"
# platform: a fake nm prints the archive's defined globals in nm -m -A form, so the cases run on any host
cat > "$D/nm" <<'X'
#!/bin/sh
cat "$FAKE_NM_OUT"
X
nmline() { printf 'librecaulk.a:%s: 0000000000000000 (__TEXT,__text) external _%s\n' "$1" "$2"; }
{
  nmline recaulk-foo.o foo; nmline recaulk-bar.o bar; nmline recaulk-baz.o baz; nmline recaulk-loc.o loc
  nmline recaulk-sys.o sys; nmline recaulk-secf.o secf; nmline recaulk-cfonly.o cfonly; nmline recaulk-plain.o plain
} > "$D/nm.out"
linkopt() { printf '__asm__(".linker_option \\"-framework\\", \\"%s\\"");\n' "$1"; }
{ linkopt CoreFoundation; linkopt Security; } > "$D/lo/secf.h"
linkopt CoreFoundation > "$D/lo/cfonly.h"
: > "$D/lo/plain.h"
chmod +x "$D/nm"

gen() { NM="$D/nm" FAKE_NM_OUT="$D/nm.out" sh "$G" "$D/decl" "$D/imgl" "$D/sysov" "$D/lo" "$D/lib/librecaulk.a"; }
gen > "$D/out" 2> "$D/err" || { bad "the generator failed on the fixtures: $(cat "$D/err")"; }
body() { grep -v '^#' "$1"; }
has() { body "$D/out" | grep -qxF "$1"; }
hasname() { body "$D/out" | awk -v n="$1" '$2 == n { f = 1 } END { exit !f }'; }

has "system foo" || bad "headers-only: foo stdlib.h is not in the set as system"
! hasname bar || bad "headers-only: bar, an ABI-only entry, is in the set"
! hasname baz || bad "cxx-out: baz, a c++ entry, is in the set"
! hasname loc || bad "image-local-out: loc, an image-local name, is in the set"
! hasname sys || bad "system-overrides-out: sys, which 10.9 exports, is in the set"
has "security secf" || bad "group-precedence: CoreFoundation and Security link options are not security"
has "corefoundation cfonly" || bad "group-precedence: a CoreFoundation-only member is not corefoundation"
has "system plain" || bad "group-precedence: a member with no link options is not system"
LC_ALL=C sort "$D/out" | cmp -s - "$D/out" || bad "the list is not sorted"

# spec: build/dlsym-backfills.sh -- case undefined-fails, a set name the archive does not define
grep -v 'external _plain$' "$D/nm.out" > "$D/nm.out2"
if NM="$D/nm" FAKE_NM_OUT="$D/nm.out2" sh "$G" "$D/decl" "$D/imgl" "$D/sysov" "$D/lo" "$D/lib/librecaulk.a" > /dev/null 2> "$D/err2"; then
  bad "undefined-fails: the generator passed with plain undefined"
else
  grep -qw plain "$D/err2" || bad "undefined-fails: the failure does not name plain: $(cat "$D/err2")"
fi

# spec: build/dlsym-backfills.sh -- case private-only-fails, a name defined only private external is not defined
{ cat "$D/nm.out"; printf 'librecaulk.a:recaulk-hid.o: 0000000000000000 (__TEXT,__text) private external _hid\n'; } > "$D/nm.out3"
printf 'hid string.h\n' | cat "$D/decl" - > "$D/decl3"
if NM="$D/nm" FAKE_NM_OUT="$D/nm.out3" sh "$G" "$D/decl3" "$D/imgl" "$D/sysov" "$D/lo" "$D/lib/librecaulk.a" > /dev/null 2> "$D/err3"; then
  bad "private-only-fails: the generator passed with hid private external"
else
  grep -qw hid "$D/err3" || bad "private-only-fails: the failure does not name hid: $(cat "$D/err3")"
fi

# spec: build/dlsym-backfills.sh -- case fwd-owner-fails, a name only a forwarding member defines
{ cat "$D/nm.out"; printf 'librecaulk.a:fwd-1.o: 0000000000000000 (__TEXT,__text) external _fwdonly\n'; } > "$D/nm.out4"
printf 'fwdonly string.h\n' | cat "$D/decl" - > "$D/decl4"
if NM="$D/nm" FAKE_NM_OUT="$D/nm.out4" sh "$G" "$D/decl4" "$D/imgl" "$D/sysov" "$D/lo" "$D/lib/librecaulk.a" > /dev/null 2> "$D/err4"; then
  bad "fwd-owner-fails: the generator passed with fwdonly owned by fwd-1.o"
else
  grep -qw fwdonly "$D/err4" || bad "fwd-owner-fails: the failure does not name fwdonly: $(cat "$D/err4")"
fi

# spec: build/dlsym-backfills.sh -- case real-list, needs a build
rc=0
( . tests/helpers/built.sh
  [ "$RECAULK_TEST_PHASE" != run ] || exit 77
  L="$T/share/recaulk/dlsym-backfills.txt"
  [ -f "$L" ] || { echo "FAIL: real-list: the build has no $L"; exit 1; }
  r=0
  grep -qxF "security SecTrustEvaluateWithError" "$L" || { echo "FAIL: real-list: no security SecTrustEvaluateWithError"; r=1; }
  # spec: build/dlsym-backfills.sh -- clonefile's code is in mp-clonefile.o (MacPorts'), so its group comes from the ar -x path; it needs no framework
  grep -qxF "system clonefile" "$L" || { echo "FAIL: real-list: no system clonefile (an mp-* owner)"; r=1; }
  for n in posix_spawn_file_actions_addchdir_np __chk_fail; do
    ! awk -v n="$n" '$0 !~ /^#/ && $2 == n { f = 1 } END { exit !f }' "$L" || { echo "FAIL: real-list: $n is in the list"; r=1; }
  done
  NM="$NM" AR="$AR" sh "$R/build/dlsym-backfills.sh" "$R/build/declarations.txt" "$R/build/image-local-backfills.txt" \
    "$T/share/recaulk/system-overrides.txt" "$W/link-options" "$T/lib/librecaulk.a" "$W/link-options.map" \
    | grep -v '^#' > "$D/real.gen"
  grep -v '^#' "$L" | LC_ALL=C sort > "$D/real.body"
  cmp -s "$D/real.body" "$D/real.gen" || { echo "FAIL: real-list: the built list is not the generator's output on the real inputs"; r=1; }
  exit $r
) || rc=$?
case "$rc" in
  0) ;;
  77) echo "SKIP: real-list needs a build" ;;
  *) fail=1 ;;
esac

[ "$fail" = 0 ] || exit 1
echo "PASS: dlsym-backfills-list"
