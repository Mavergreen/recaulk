#!/bin/sh
# platform: host-agnostic -- runs build/pre-release-check.sh against stub tests; nothing is built
# spec: README.md "Releasing" -- build/pre-release-check.sh runs the command-line-tools tests, each with
#       SHIPYARD_NO_CACHE=1 and SHIPYARD_FIXTURE_HONESTY=1, and exits 0 only if every one exits 0: a skip (77) or a
#       failure fails it, and each test gets one PASS, SKIP or FAIL line
# spec: build/pre-release-check.sh usage -- before any test it runs build/build-lib.sh into the release build directory,
#       in the caller's environment (so a seed is used where one can be), and the tests read that directory; a
#       build that fails fails the check, and no test runs
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/.."
root="$(pwd)"
fail=0
bad() { echo "FAIL: $*"; fail=1; }
d="$(mktemp -d "${TMPDIR:-/tmp}/pre-release-check-test.XXXXXX")"
trap 'rm -rf "${d:?}"' EXIT
names="plain-build plain-build-parity recaulk-config system-linker dlsym-link-ld64 objc-workspace-reference-root"

# spec: tests/pre-release-check-test.sh header -- stubs NAME=CODE...: a tests directory whose tests record the two variables they get and exit with CODE
stubs() {
  rm -rf "${d:?}/t" "$d/seen"
  mkdir -p "$d/t" "$d/seen"
  for _n in $names; do
    printf '%s\n' '#!/bin/sh' \
      "echo \"\${SHIPYARD_NO_CACHE-<unset>} \${SHIPYARD_FIXTURE_HONESTY-<unset>}\" > \"$d/seen/$_n\"" \
      "[ -f \"$d/seen/build\" ] && echo \"\$RECAULK_BUILD\" > \"$d/seen/$_n.after-build\"" \
      "exit 0" > "$d/t/$_n.sh"
  done
  printf '%s\n' '#!/bin/sh' \
    "echo \"\${RECAULK_BUILD-<unset>} \${SHIPYARD_NO_CACHE-<unset>} \${SHIPYARD_FIXTURE_HONESTY-<unset>}\" > \"$d/seen/build\"" \
    "exit \${STUB_BUILD_RC:-0}" > "$d/build-lib.sh"
  for _a in "$@"; do
    printf '%s\n' '#!/bin/sh' \
      "echo \"\${SHIPYARD_NO_CACHE-<unset>} \${SHIPYARD_FIXTURE_HONESTY-<unset>}\" > \"$d/seen/${_a%%=*}\"" \
      "echo stub says hello" "exit ${_a#*=}" > "$d/t/${_a%%=*}.sh"
  done
}
run() {
  (unset RECAULK_BUILD SHIPYARD_NO_CACHE SHIPYARD_FIXTURE_HONESTY
  RECAULK_PRE_RELEASE_TESTS="$d/t" RECAULK_PRE_RELEASE_BUILD_LIB="$d/build-lib.sh" sh build/pre-release-check.sh \
    > "$d/out" 2>&1) && rc=0 || rc=$?
}

stubs
run
[ "$rc" = 0 ] || { bad "all exit 0 but the check exited $rc"; cat "$d/out"; }
grep -qx 'pre-release-check: all 6 passed, none skipped ([0-9]*s)' "$d/out" || bad "the check did not count its six tests: $(tail -n 1 "$d/out")"
for n in $names; do
  grep -q "^PASS.*$n" "$d/out" || bad "no PASS line for $n"
  [ "$(cat "$d/seen/$n" 2>/dev/null)" = "1 1" ] || bad "$n did not get SHIPYARD_NO_CACHE=1 SHIPYARD_FIXTURE_HONESTY=1: $(cat "$d/seen/$n" 2>/dev/null)"
done

# spec: tests/pre-release-check-test.sh header -- the build ran first, unseeded only by what the caller set: no
#       SHIPYARD_NO_CACHE or SHIPYARD_FIXTURE_HONESTY, and RECAULK_BUILD as the caller left it; each test ran after it,
#       reading the build directory it built
[ "$(cat "$d/seen/build" 2>/dev/null)" = "<unset> <unset> <unset>" ] \
  || bad "build-lib.sh did not run first in the caller's environment: $(cat "$d/seen/build" 2>/dev/null || echo 'it did not run')"
want="$(unset MAVERICKS_ROOT RECAULK_BUILD; . build/lib.sh > /dev/null 2>&1; recaulk_build_dir)"
for n in $names; do
  [ "$(cat "$d/seen/$n.after-build" 2>/dev/null)" = "$want" ] \
    || bad "$n did not run after the build, reading $want: $(cat "$d/seen/$n.after-build" 2>/dev/null || echo 'no build before it')"
done
stubs
# platform: an assignment before a function call outlives the call in bash's POSIX mode (10.9's sh), so a subshell
rc=0
(STUB_BUILD_RC=3; export STUB_BUILD_RC; run; exit "$rc") || rc=$?
[ "$rc" != 0 ] || bad "a failed build did not fail the check"
[ ! -f "$d/seen/plain-build" ] || bad "a test ran after the build failed"

stubs system-linker=77
run
[ "$rc" != 0 ] || bad "a skipped test did not fail the check"
grep -q "^SKIP.*system-linker" "$d/out" || bad "no SKIP line for system-linker"
grep -q "^PASS.*plain-build\$\|^PASS.*plain-build " "$d/out" || bad "the other tests were not run after a skip"

stubs recaulk-config=1
run
[ "$rc" != 0 ] || bad "a failed test did not fail the check"
grep -q "^FAIL.*recaulk-config" "$d/out" || bad "no FAIL line for recaulk-config"
grep -q 'stub says hello' "$d/out" || bad "a failed test's output was not shown"

stubs
rm "$d/t/plain-build-parity.sh"
run
[ "$rc" != 0 ] || bad "a missing test did not fail the check"

[ "$fail" = 0 ] && echo "pre-release-check-test: ok"
exit "$fail"
