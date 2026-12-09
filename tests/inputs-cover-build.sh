#!/bin/sh
# platform: host-agnostic -- computes input keys only; it runs none of the tests it reads
# spec: README.md "Tests" -- a test that reads the build declares it in "# inputs:" as $RECAULK_BUILD/...: its key
#       changes when one byte of any build file it declares changes, and stays when only test-bin/ (test programs)
#       or tools/ (fetched pins) changes, neither an input. Every test with "# inputs:" declares
#       $RECAULK_PASS_CLEAN/test.sh (build/test.sh). A test left without "# inputs:" on purpose has none, so no one
#       adds one without revisiting why.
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

# platform: the header's "# inputs:" lines, as a prefix of the file, one token per line
inputs_of() { sed -n '/^#/!q; s/^#[[:space:]]*inputs:[[:space:]]*//p' "$1" | tr ' \t' '\n\n' | grep -v '^$' || :; }

# spec: tests/inputs-cover-build.sh header -- every keyed test declares $RECAULK_PASS_CLEAN/test.sh, so it has no
#       key, and runs, unless build/test.sh found its caller's environment clean
keyed="$(recaulk_keyed_tests)" || { echo "FAIL: cannot list the tests that declare \"# inputs:\""; exit 1; }
for f in $keyed; do
  toks="$(inputs_of "$f")"
  [ -n "$toks" ] || { bad "recaulk_keyed_tests lists $f, whose header has no input"; continue; }
  printf '%s\n' "$toks" | grep -qxF '$RECAULK_PASS_CLEAN/test.sh' \
    || bad "$f declares \"# inputs:\" without \$RECAULK_PASS_CLEAN/test.sh, so it is reused whatever its caller set"
  t="$(basename "$f" .sh)"
  case " $reads_build " in *" $t "*) continue ;; esac
  if printf '%s\n' "$toks" | grep -q '^\$RECAULK_BUILD/'; then reads_build="$reads_build $t"; fi
done

# spec: tests/inputs-cover-build-fail-first.sh -- a check above that failed is a FAIL, not hidden by the SKIP below
[ "$fail" = 0 ] || exit 1
src="$(recaulk_build_dir)"
[ -f "$src/stage/usr/local/mavergreen/recaulk/lib/librecaulk.a" ] \
  || { echo "SKIP: not built ($src): run sh build/build-lib.sh first"; exit 77; }
(recaulk_fixture_env) \
  || { echo "FAIL: no shipyard input-key library or components (SHIPYARD_SCRIPTS=${SHIPYARD_SCRIPTS:-})"; exit 1; }

d="$(mktemp -d "${TMPDIR:-/tmp}/inputs-cover-build.XXXXXX")"
trap 'chmod -R u+w "$d" 2>/dev/null; rm -rf "${d:?}"' EXIT
B="$d/build"
mkdir -p "$B/test-bin/some-test" "$B/tools/some-tool"
echo one > "$B/test-bin/some-test/prog"
echo one > "$B/tools/some-tool/bin"

# spec: tests/inputs-cover-build.sh header -- key TEST: TEST's key over the copy of the build, computed as every
#       fixture caller computes one (recaulk_fixture_env), with RECAULK_PASS_CLEAN as build/test.sh sets it, or
#       nothing with the reason on stderr
key() {
  (RECAULK_BUILD="$B" RECAULK_PASS_CLEAN="$MAVERICKS_ROOT/build" && export RECAULK_BUILD RECAULK_PASS_CLEAN \
    && recaulk_fixture_env && input_key "tests/$1.sh")
}

# spec: tests/inputs-cover-build.sh header -- flip FILE: one byte of FILE changes, in place
flip() {
  _fl_b="$(od -An -tx1 -N1 "$1" | tr -d ' \n')"
  if [ "$_fl_b" = 58 ]; then _fl_c=Y; else _fl_c=X; fi
  printf '%s' "$_fl_c" | dd of="$1" bs=1 count=1 conv=notrunc 2> /dev/null
}

for t in $reads_build; do
  [ -f "tests/$t.sh" ] || { bad "tests/$t.sh is listed as reading the build and does not exist"; continue; }
  globs="$(inputs_of "tests/$t.sh" | sed -n 's|^\$RECAULK_BUILD/||p')"
  [ -n "$globs" ] \
    || { bad "tests/$t.sh is listed as reading the build and declares no \$RECAULK_BUILD/ input"; continue; }
  # spec: tests/inputs-cover-build.sh header -- the copy holds what the test declares from the build: each glob's
  #       part before its first wildcard
  roots=
  for g in $globs; do
    r="${g%%\**}"; r="${r%/}"
    [ -e "$src/$r" ] || { bad "tests/$t.sh declares \$RECAULK_BUILD/$g, and the build has no $r"; continue; }
    if [ ! -e "$B/$r" ]; then mkdir -p "$B/$(dirname "$r")"; cp -pR "$src/$r" "$B/$r"; chmod -R u+w "$B/$r"; fi
    roots="$roots $r"
  done
  k0="$(key "$t" 2> "$d/err")" || { bad "tests/$t.sh has no key: $(head -n 1 "$d/err")"; continue; }
  echo two > "$B/test-bin/some-test/prog"
  echo new > "$B/test-bin/some-test/other"
  echo two > "$B/tools/some-tool/bin"
  echo new > "$B/tools/some-tool/other"
  k1="$(key "$t" 2> "$d/err")" \
    || { bad "tests/$t.sh has no key once test-bin/ and tools/ change: $(head -n 1 "$d/err")"; continue; }
  [ "$k1" = "$k0" ] || bad "tests/$t.sh's key changes when only test-bin/ and tools/ change"
  for r in $roots; do
    if [ -d "$B/$r" ]; then f="$(find "$B/$r" -type f | sort | head -n 1)"; else f="$B/$r"; fi
    [ -n "$f" ] && [ -f "$f" ] || { bad "the build's $r holds no file to change"; continue; }
    cp -p "$f" "$d/saved"
    flip "$f"
    if cmp -s "$f" "$d/saved"; then bad "flip did not change $f"; continue; fi
    k2="$(key "$t" 2> "$d/err")" || { bad "tests/$t.sh has no key once $r changes: $(head -n 1 "$d/err")"; continue; }
    [ "$k2" != "$k0" ] || bad "tests/$t.sh's key does not change when one byte of the build's ${f#"$B"/} changes"
    cp -p "$d/saved" "$f"
  done
  rm -f "$B/test-bin/some-test/other" "$B/tools/some-tool/other"
  echo one > "$B/test-bin/some-test/prog"
  echo one > "$B/tools/some-tool/bin"
done

[ "$fail" = 0 ] && echo "PASS: inputs-cover-build"
exit "$fail"
