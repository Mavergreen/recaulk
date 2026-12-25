#!/bin/sh
# platform: macOS-only -- Darwin 13, the system clang
# spec: README.md "Building from a clone" -- there is one library build: `make` with 10.9's own clang and SDK, in a clone,
#       carries the same archive members, the same exported symbols per member and per dylib, the same symbol lists
#       and notices, and the same Objective-C provider manifest (less what names the compiler and SDK) as the release
#       build's stage in RECAULK_BUILD, which build/build-lib.sh made with clang22 and the pinned SDK. The clone and
#       its make are the plain-make-spaced fixture, which tests/plain-build.sh reads too.
# spec: tests/fixtures/plain-make-spaced.fixture.sh header -- no "# inputs:": the fixture this reads is keyed on
#       10.9's command-line tools, and a test's own key cannot hold them yet, so a pass record would stay CACHED
#       across an xcode-select or a reinstall of the tools; on a warm fixture this runs in seconds
set -eu
cd "$(dirname "$0")/.."
[ "$(uname -s)" = Darwin ] && [ "$(uname -r | cut -d. -f1)" = 13 ] \
  || { echo "SKIP: the plain build is 10.9's system clang and SDK, so it runs on Darwin 13"; exit 77; }
[ -x /usr/bin/clang ] && /usr/bin/clang --version > /dev/null 2>&1 \
  || { echo "SKIP: no command-line tools (/usr/bin/clang)"; exit 77; }
git --version > /dev/null 2>&1 || { echo "SKIP: no git that runs"; exit 77; }
. build/lib.sh
. tests/helpers/plain-clone.sh
. tests/helpers/plain-make.sh
if [ -z "${RECAULK_BUILD:-}" ]; then
  RECAULK_BUILD="$(recaulk_build_dir)"
fi
S="$RECAULK_BUILD/stage/usr/local/mavergreen/recaulk"
[ -f "$S/lib/librecaulk.a" ] || { echo "SKIP: not built: run sh build/build-lib.sh first ($S)"; exit 77; }
S="$(cd "$S" && pwd -P)"
RW="$(cd "$RECAULK_BUILD/work" && pwd -P)"
fail=0
bad() { echo "FAIL: $*"; fail=1; }
# spec: tests/fixtures/plain-make-spaced.fixture.sh header -- the plain build: the system's tools and make's
#       defaults, nothing else, its OUT and WORK the clone's out/ and obj/
(recaulk_fixture_env) \
  || { echo "FAIL: no shipyard input-key library or components (SHIPYARD_SCRIPTS=${SHIPYARD_SCRIPTS:-})"; exit 1; }
fx="$(plain_make_fixture)" \
  || { echo "FAIL: make failed in a plain clone (fixture plain-make-spaced; its log is named above)"; exit 1; }
C="$fx/plain build/re caulk"
P="$C/out"
D="$(mktemp -d "${TMPDIR:-/tmp}/plain build parity.XXXXXX")"
D="$(cd "$D" && pwd -P)"
trap 'rm -rf "${D:?}"' EXIT

# spec: README.md "Building from a clone" -- same LABEL FILE-A FILE-B prints each difference of two sorted sets, as
#       "only in the plain build" or "only in the release build"
same() {
  LC_ALL=C comm -23 "$2" "$3" | awk -v l="$1" '{ print "FAIL: " l " only in the plain build: " $0 }' > "$D/diff"
  LC_ALL=C comm -13 "$2" "$3" | awk -v l="$1" '{ print "FAIL: " l " only in the release build: " $0 }' >> "$D/diff"
  # spec: README.md "Building from a clone" -- an empty set on either side is a list this test failed to read, not agreement
  [ -s "$2" ] || { echo "FAIL: $1: the plain build's set is empty"; fail=1; }
  [ -s "$3" ] || { echo "FAIL: $1: the release build's set is empty"; fail=1; }
  [ -s "$D/diff" ] || return 0
  cat "$D/diff"; fail=1
}
# platform: 10.9's clang 6 gives each function with an unwind entry a global "<name>.eh" exception-frame symbol;
#           clang22 gives none. It is the compiler's bookkeeping, named for its function, and no caller links to it
# platform: a block's copy and destroy helpers are compiler-generated and declared nowhere: clang22 makes them weak
#           private externs (___copy_helper_block_8_32b, which build/rename-maps.sh renames ___recaulk_...), clang 6
#           makes them non-external (___copy_helper_block_); their linkage is the compiler version's, not an API
# spec: README.md "Building from a clone" -- these two compiler artifacts are left out of the exported sets, and
#       nothing else is
ARTIFACT='[.]eh$|^___(recaulk_)?(copy|destroy)_helper_block_'
no_artifacts() { grep -Ev "$ARTIFACT" || :; }
# platform: exports DIR FILE prints FILE's "nm -gU" names, run from FILE's own directory, so 10.9's nm heads an
#           archive's members with no path, which could hold spaces
exports() { (cd "$1" && /usr/bin/nm -gU "$2") | awk 'NF >= 3 { print $NF }' | no_artifacts | LC_ALL=C sort -u; }
# spec: build/gen-trampolines.sh -- by_forward FORWARD names each fwd-<i>.o in column 1 by the forwarded name on
#       line i of that build's FORWARD, as fwd(<name>).o, so one name more or less is one difference, not a
#       renumbering of every trampoline after it; what a trampoline exports is still compared against that name
by_forward() {
  awk -v F="$1" 'BEGIN { while ((getline l < F) > 0) if (l != "") n[++i] = l }
    $1 ~ /^fwd-[0-9]+\.o$/ { k = substr($1, 5) + 0; if (k in n) $1 = "fwd(" n[k] ").o" } { print }'
}
# spec: README.md "Building from a clone" -- member_exports DIR ARCHIVE FORWARD prints "member name" per exported name
#       of each member, the artifacts above left out
member_exports() {
  (cd "$1" && /usr/bin/nm -gU "$2") | awk -v a="$2" '
    index($0, a "(") == 1 && /\):$/ { m = substr($0, length(a) + 2); sub(/\):$/, "", m); next }
    NF >= 3 { print m, $NF }' | awk -v re="$ARTIFACT" '$2 !~ re' | by_forward "$3" | LC_ALL=C sort -u
}

# spec: build/build-tree.sh -- the forwarded set, which names the trampolines libRecaulkSystem.dylib carries
cp "$C/obj/x86_64/forward/symbols.txt" "$D/plain.forward" 2> /dev/null || bad "make left no WORK/x86_64/forward/symbols.txt"
cp "$RW/x86_64/forward/symbols.txt" "$D/release.forward" 2> /dev/null || bad "the release build left no work/x86_64/forward/symbols.txt"
touch "$D/plain.forward" "$D/release.forward"
(cd "$P/lib" && find . -type f) | LC_ALL=C sort > "$D/plain.files"
# spec: README.md "arm64" -- a release build whose compiler targets AArch64 adds the arm64 back-fills, which make never builds
(cd "$S/lib" && find . -type f) | grep -vx './librecaulk-arm64.a' | LC_ALL=C sort > "$D/release.files"
same "lib/ holds" "$D/plain.files" "$D/release.files"
# spec: README.md "Building from a clone" -- has_both FILE: FILE (relative to lib/) is in both builds; librecaulk.a and
#       libRecaulkSystem.dylib missing from either is a failure, the others' absence is the "lib/ holds" difference above
has_both() {
  [ -f "$P/lib/$1" ] && [ -f "$S/lib/$1" ] && return 0
  case "$1" in librecaulk.a|libRecaulkSystem.dylib) bad "lib/$1 is not in both builds" ;; esac
  return 1
}
for a in librecaulk.a librecaulk-objc.a librecaulk-cxxabi-exports.a librecaulk-dlsym.a; do
  has_both "$a" || continue
  /usr/bin/ar -t "$P/lib/$a" | grep -v '^__\.SYMDEF' | by_forward "$D/plain.forward" | LC_ALL=C sort > "$D/plain.members"
  /usr/bin/ar -t "$S/lib/$a" | grep -v '^__\.SYMDEF' | by_forward "$D/release.forward" | LC_ALL=C sort > "$D/release.members"
  same "$a member" "$D/plain.members" "$D/release.members"
  member_exports "$P/lib" "$a" "$D/plain.forward" > "$D/plain.exports"
  member_exports "$S/lib" "$a" "$D/release.forward" > "$D/release.exports"
  same "$a member's export" "$D/plain.exports" "$D/release.exports"
done
for l in libRecaulkSystem.dylib libRecaulkObjC.dylib stand-in/libRecaulkAppKit.dylib; do
  has_both "$l" || continue
  exports "$(dirname "$P/lib/$l")" "$(basename "$l")" > "$D/plain.exports"
  exports "$(dirname "$S/lib/$l")" "$(basename "$l")" > "$D/release.exports"
  same "$l export" "$D/plain.exports" "$D/release.exports"
done

(cd "$P/share/recaulk" && ls) | grep -e '\.txt$' -e '^notices\.tsv$' | LC_ALL=C sort > "$D/plain.share"
(cd "$S/share/recaulk" && ls) | grep -e '\.txt$' -e '^notices\.tsv$' | grep -vx arm64-exports.txt | LC_ALL=C sort > "$D/release.share"
same "share/recaulk holds" "$D/plain.share" "$D/release.share"
for f in $(LC_ALL=C comm -12 "$D/plain.share" "$D/release.share") forward; do
  if [ "$f" = forward ]; then a="$D/plain.forward"; b="$D/release.forward"; n=forward/symbols.txt
  else a="$P/share/recaulk/$f"; b="$S/share/recaulk/$f"; n="share/recaulk/$f"; fi
  [ -f "$a" ] && [ -f "$b" ] || continue
  # spec: README.md "How to use" -- unexported-symbols.txt is librecaulk.a's "nm -gU" names, an exported set
  if [ "$f" = unexported-symbols.txt ]; then
    no_artifacts < "$a" > "$D/plain.list"; a="$D/plain.list"
    no_artifacts < "$b" > "$D/release.list"; b="$D/release.list"
  fi
  if ! cmp -s "$a" "$b"; then
    diff "$a" "$b" | sed -n 's/^</plain:  /p; s/^>/release:/p' | head -20 | sed "s|^|FAIL: $n differs, |"
    fail=1
  fi
done

# spec: README.md "Objective-C methods" -- objc-providers.json records the build: its compiler and SDK fields differ
#       by toolchain, and so does archive_sha256, since the archive's bytes are that compiler's output (its members
#       and exports are compared above), so those three are left out and the rest must match
nobuild() { grep -v -e '^ *"compiler_identity" :' -e '^ *"sdk_settings_sha256" :' -e '^ *"archive_sha256" :' "$1"; }
j=share/recaulk/objc-providers.json
if [ -f "$P/$j" ] && [ -f "$S/$j" ]; then
  nobuild "$P/$j" > "$D/plain.json"
  nobuild "$S/$j" > "$D/release.json"
  if ! cmp -s "$D/plain.json" "$D/release.json"; then
    diff "$D/plain.json" "$D/release.json" | sed -n 's/^</plain:  /p; s/^>/release:/p' | head -20 \
      | sed "s|^|FAIL: $j differs, |"
    fail=1
  fi
else
  bad "$j is not in both builds"
fi
[ "$fail" = 0 ] && echo "PASS: plain-build-parity"
exit "$fail"
