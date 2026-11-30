#!/bin/sh
# platform: macOS-only -- Darwin 13, the system clang
# spec: build/build-tree.sh header -- `make`, with no variables, in a clone whose path holds a space, builds the
#       library tree with 10.9's own clang, SDK and command-line tools and nothing installed, writes nothing outside
#       the clone, and its librecaulk.a passes tests/libm-fixes-test.sh (fma, fmal, truncl and their exceptions)
#       built with that clang
set -eu
cd "$(dirname "$0")/.."
[ "$(uname -s)" = Darwin ] && [ "$(uname -r | cut -d. -f1)" = 13 ] \
  || { echo "SKIP: the plain build is 10.9's system clang and SDK, so it runs on Darwin 13"; exit 77; }
[ -x /usr/bin/clang ] && /usr/bin/clang --version > /dev/null 2>&1 \
  || { echo "SKIP: no command-line tools (/usr/bin/clang)"; exit 77; }
git --version > /dev/null 2>&1 || { echo "SKIP: no git that runs"; exit 77; }
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/plain build.XXXXXX")"
D="$(cd "$D" && pwd -P)"
trap 'rm -rf "${D:?}"' EXIT
C="$D/re caulk"
# platform: --no-hardlinks, since TMPDIR may be on another volume than the checkout, where git's hard links fail
git clone -q --local --no-hardlinks . "$C"
# spec: build/build-tree.sh header -- the clone is what a commit would hold: the checkout's uncommitted changes to
#       tracked files go with it; an untracked new file does not, so it is tested only once it is added
# platform: a contributor's diff.noprefix, diff.external or color.diff=always would change what git diff prints, so the
#           prefixes are named and colour is off
git diff --binary --no-color --no-ext-diff --src-prefix=a/ --dst-prefix=b/ HEAD > "$D/uncommitted.diff"
if [ -s "$D/uncommitted.diff" ]; then
  (cd "$C" && git apply "$D/uncommitted.diff") || { echo "FAIL: the uncommitted changes do not apply to the clone"; exit 1; }
fi
mkdir "$D/tmp"
# spec: build/build-tree.sh header -- nothing but the system's tools: the environment is emptied, PATH is the
#       system's alone, and TMPDIR is an empty directory checked afterwards
plain() { (cd "$C" && env -i HOME="$HOME" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$D/tmp/" "$@"); }
plain /usr/bin/make > "$D/make.log" 2>&1 || { tail -30 "$D/make.log"; echo "FAIL: make failed in $C"; exit 1; }
O="$C/out"
for f in lib/librecaulk.a lib/librecaulk-objc.a lib/libRecaulkSystem.dylib lib/stand-in/libRecaulkAppKit.dylib \
    include/recaulk/sys/cdefs.h share/recaulk/unexported-symbols.txt; do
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
left="$(ls -A "$D/tmp")"
[ -z "$left" ] || bad "make wrote to TMPDIR: $left"
# spec: tests/libm-fixes-test.sh -- its programs, built against out/ with the tools make test hands a test (the
#       Makefile's defaults, which tests/makefile-inputs.sh holds it to), into the clone's obj/
plain RECAULK_TREE="$O" RECAULK_WORK="$C/obj" CC=clang CXX=clang++ AR=ar NM=nm LIPO=lipo \
  TARGET_FLAGS=-mmacosx-version-min=10.9 MAKE=/usr/bin/make sh tests/libm-fixes-test.sh > "$D/libm.log" 2>&1 \
  || { cat "$D/libm.log"; bad "tests/libm-fixes-test.sh failed against the plain build"; }
grep -q '^libm-fixes OK$' "$D/libm.log" || bad "tests/libm-fixes-test.sh did not run to its end: $(cat "$D/libm.log")"
left="$(ls -A "$D/tmp")"
[ -z "$left" ] || bad "tests/libm-fixes-test.sh wrote to TMPDIR: $left"
[ "$fail" = 0 ] && { sed -n 's/^fma: //p' "$D/libm.log"; echo "PASS: plain-build"; }
exit "$fail"
