#!/bin/sh
# platform: host-agnostic -- computes input keys only; it runs none of the tests it reads
# spec: README.md "Tests" -- a test that reads the build declares it in "# inputs:" as $RECAULK_BUILD/...: its key
#       changes when one byte of the build's stage changes, and stays when only test-bin/ (test programs, never an
#       input) changes. A test left without "# inputs:" on purpose has none, so no one adds one without revisiting why.
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/.."
. build/lib.sh
fail=0
bad() { echo "FAIL: $*"; fail=1; }

# spec: tests/inputs-cover-build.sh header -- the tests that read the build; any other test whose "# inputs:" names
#       $RECAULK_BUILD/ is checked too
reads_build="headers objc-provider-groups"
# spec: tests/inputs-cover-build.sh header -- each test here has no "# inputs:", because its result depends on
#       something a test's key cannot name yet (shipyard QUEUE 264): run-repo-tests keys a test in its own
#       environment, and these find a tool there that no pin names, so a pass record would stay CACHED across a
#       change of that tool. Each one's own header says the same.
#   makefile-inputs: what it tests is make, and its make is the host's (/usr/bin/make, from the command-line tools,
#     on a Mac; make on PATH elsewhere)
#   sdk-metadata-compile: an installed clang22 at whatever version (/usr/local/mavergreen/clang22, or -cross),
#     an installed shipyard-cmake, and shipyard's cmake modules beside its scripts
undeclared="makefile-inputs sdk-metadata-compile"

for t in $undeclared; do
  [ -f "tests/$t.sh" ] || { bad "tests/$t.sh is listed as undeclared on purpose and does not exist"; continue; }
  ! grep -Eq '^#[[:space:]]*inputs:' "tests/$t.sh" \
    || bad "tests/$t.sh declares \"# inputs:\": its reason for having none is in this test's header; revisit it first"
done

src="$(recaulk_build_dir)"
[ -f "$src/stage/usr/local/mavergreen/recaulk/lib/librecaulk.a" ] \
  || { echo "SKIP: not built ($src): run sh build/build-lib.sh first"; exit 77; }
(recaulk_fixture_env) \
  || { echo "FAIL: no shipyard input-key library or components (SHIPYARD_SCRIPTS=${SHIPYARD_SCRIPTS:-})"; exit 1; }

d="$(mktemp -d "${TMPDIR:-/tmp}/inputs-cover-build.XXXXXX")"
trap 'chmod -R u+w "$d" 2>/dev/null; rm -rf "${d:?}"' EXIT
B="$d/build"
mkdir "$B"
cp -pR "$src/stage" "$src/work" "$src/build-tools.txt" "$B/"
chmod -R u+w "$B"
mkdir -p "$B/test-bin/some-test"
echo one > "$B/test-bin/some-test/prog"

for f in tests/*.sh; do
  t="$(basename "$f" .sh)"
  case " $reads_build " in *" $t "*) continue ;; esac
  # platform: the header's "# inputs:" lines, as a prefix: whatever names $RECAULK_BUILD/ joins the covered tests
  if sed -n '/^#/!q; /^#[[:space:]]*inputs:/p' "$f" | grep -q '\$RECAULK_BUILD/'; then reads_build="$reads_build $t"; fi
done

# spec: tests/inputs-cover-build.sh header -- key TEST: TEST's key over the copy of the build, computed as every
#       fixture caller computes one (recaulk_fixture_env), or nothing with the reason on stderr
key() { (RECAULK_BUILD="$B" && export RECAULK_BUILD && recaulk_fixture_env && input_key "tests/$1.sh"); }

# spec: tests/inputs-cover-build.sh header -- flip FILE: one byte of FILE changes, in place
flip() {
  _fl_b="$(od -An -tx1 -N1 "$1" | tr -d ' \n')"
  if [ "$_fl_b" = 58 ]; then _fl_c=Y; else _fl_c=X; fi
  printf '%s' "$_fl_c" | dd of="$1" bs=1 count=1 conv=notrunc 2> /dev/null
}

stagefile="$B/stage/usr/local/mavergreen/recaulk/include/recaulk/sys/cdefs.h"
[ -f "$stagefile" ] || { echo "FAIL: the build has no $stagefile to change"; exit 1; }
for t in $reads_build; do
  [ -f "tests/$t.sh" ] || { bad "tests/$t.sh is listed as reading the build and does not exist"; continue; }
  k0="$(key "$t" 2> "$d/err")" || { bad "tests/$t.sh has no key: $(head -n 1 "$d/err")"; continue; }
  echo two > "$B/test-bin/some-test/prog"
  echo new > "$B/test-bin/some-test/other"
  k1="$(key "$t" 2> "$d/err")" || { bad "tests/$t.sh has no key once test-bin/ changes: $(head -n 1 "$d/err")"; continue; }
  [ "$k1" = "$k0" ] || bad "tests/$t.sh's key changes when only test-bin/ changes"
  cp -p "$stagefile" "$d/saved"
  flip "$stagefile"
  cmp -s "$stagefile" "$d/saved" && { bad "flip did not change $stagefile"; continue; }
  k2="$(key "$t" 2> "$d/err")" || { bad "tests/$t.sh has no key once the stage changes: $(head -n 1 "$d/err")"; continue; }
  [ "$k2" != "$k0" ] || bad "tests/$t.sh's key does not change when one byte of the build's stage changes"
  cp -p "$d/saved" "$stagefile"
  rm -f "$B/test-bin/some-test/other"
  echo one > "$B/test-bin/some-test/prog"
done

[ "$fail" = 0 ] && echo "PASS: inputs-cover-build"
exit "$fail"
