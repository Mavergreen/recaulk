#!/bin/sh
# platform: macOS-only -- Darwin 13, the system clang
# spec: build/build-tree.sh header -- `make`, with no variables, in a clone whose path holds a space, builds the
#       library tree with 10.9's own clang, SDK and command-line tools and nothing installed, writes nothing outside
#       the clone, and its librecaulk.a passes tests/libm-fixes-test.sh (fma, fmal, truncl and their exceptions)
#       built with that clang. The clone and its make are the plain-make-spaced fixture, which
#       tests/plain-build-parity.sh reads too.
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
(recaulk_fixture_env) \
  || { echo "FAIL: no shipyard input-key library or components (SHIPYARD_SCRIPTS=${SHIPYARD_SCRIPTS:-})"; exit 1; }
fx="$(plain_make_fixture)" \
  || { echo "FAIL: make failed in a plain clone (fixture plain-make-spaced; its log is named above)"; exit 1; }
fail=0
bad() { echo "FAIL: $*"; fail=1; }
C="$fx/plain build/re caulk"
O="$C/out"
# spec: build/build-tree.sh header -- make wrote nothing outside the clone and left its TMPDIR empty, as the fixture
#       recorded them
[ -f "$fx/outside-writes.txt" ] && [ -f "$fx/tmpdir-listing.txt" ] \
  || bad "the fixture recorded no outside-writes.txt or tmpdir-listing.txt"
left="$(tr '\n' ' ' < "$fx/outside-writes.txt")" || :
[ -z "$left" ] || bad "make wrote outside the clone: $left"
for f in lib/librecaulk.a lib/librecaulk-objc.a lib/librecaulk-dlsym.a lib/libRecaulkSystem.dylib \
    lib/stand-in/libRecaulkAppKit.dylib include/recaulk/sys/cdefs.h share/recaulk/unexported-symbols.txt; do
  [ -f "$O/$f" ] || bad "make left no out/$f"
done
name="$(sed -n 's/^INSTALL_NAME = //p' "$C/Makefile")"
[ -n "$name" ] || bad "the Makefile sets no INSTALL_NAME"
got="$(otool -L "$O/lib/libRecaulkSystem.dylib" | sed -n 2p | awk '{ print $1 }')"
[ "$got" = "$name" ] || bad "libRecaulkSystem.dylib is named '$got', not INSTALL_NAME ($name)"
# spec: README.md "How to use" -- unexported-symbols.txt names symbols only. platform: 10.9's nm heads each member's
#       symbols with the archive's path, which here holds two spaces, enough to pass for a symbol line
odd="$(grep -E '[(/:]' "$O/share/recaulk/unexported-symbols.txt" | head -3 | tr '\n' ' ')" || :
[ -z "$odd" ] || bad "out/share/recaulk/unexported-symbols.txt lists nm's member headers: $odd"
left="$(tr '\n' ' ' < "$fx/tmpdir-listing.txt")" || :
[ -z "$left" ] || bad "make wrote to TMPDIR: $left"
D="$(mktemp -d "${TMPDIR:-/tmp}/plain build.XXXXXX")"
D="$(cd "$D" && pwd -P)"
trap 'rm -rf "${D:?}"' EXIT
mkdir "$D/tmp" "$D/obj"
# spec: build/build-tree.sh header -- nothing but the system's tools: the environment is emptied, PATH is the
#       system's alone, and TMPDIR is an empty directory checked afterwards
plain() { env -i HOME="$HOME" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$D/tmp/" "$@"; }
# spec: tests/libm-fixes-test.sh -- its programs, built against the fixture's out/ with the tools make test hands a
#       test (the Makefile's defaults, which tests/makefile-inputs.sh holds it to), into this test's own WORK, since a
#       published fixture is read-only
plain RECAULK_TREE="$O" RECAULK_WORK="$D/obj" CC=clang CXX=clang++ AR=ar NM=nm LIPO=lipo \
  TARGET_FLAGS=-mmacosx-version-min=10.9 MAKE=/usr/bin/make sh tests/libm-fixes-test.sh > "$D/libm.log" 2>&1 \
  || { cat "$D/libm.log"; bad "tests/libm-fixes-test.sh failed against the plain build"; }
grep -q '^libm-fixes OK$' "$D/libm.log" || bad "tests/libm-fixes-test.sh did not run to its end: $(cat "$D/libm.log")"
left="$(ls -A "$D/tmp")"
[ -z "$left" ] || bad "tests/libm-fixes-test.sh wrote to TMPDIR: $left"
[ "$fail" = 0 ] && { sed -n 's/^fma: //p' "$D/libm.log"; echo "PASS: plain-build"; }
exit "$fail"
