#!/bin/sh
# platform: host-agnostic -- runs tests/guest/run-macos-tier.sh against stub tests; nothing is built
# spec: tests/guest/run-macos-tier.sh -- the 10.9 guest tier runs each of its tests with SHIPYARD_TEST_DEPTH=full and
#       SHIPYARD_FIXTURE_HONESTY=1, and exits 0 only if every one exits 0: a skip (77) or a failure fails it, a missing
#       test fails it before any runs, and each test gets one PASS, SKIP or FAIL line
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/.."
fail=0
bad() { echo "FAIL: $*"; fail=1; }
d="$(mktemp -d "${TMPDIR:-/tmp}/macos-tier-test.XXXXXX")"
trap 'rm -rf "${d:?}"' EXIT
names="$(awk '/^names="/ { on = 1; sub(/^names="/, "") } on { e = sub(/".*$/, ""); print; if (e) exit }' tests/guest/run-macos-tier.sh | tr ' ' '\n' | grep .)"
[ "$(printf '%s\n' "$names" | wc -l | tr -d ' ')" -gt 1 ] || bad "tests/guest/run-macos-tier.sh lists no tests, so this test is not reading it"
first="$(printf '%s\n' "$names" | sed -n 1p)"
last="$(printf '%s\n' "$names" | sed -n '$p')"

# spec: tests/macos-tier-test.sh header -- stubs NAME=CODE...: a tests directory whose tests record the two variables
#       they get and exit 0, or CODE for each NAME given
stubs() {
  rm -rf "${d:?}/t" "$d/seen"
  mkdir -p "$d/t" "$d/seen"
  for _n in $names; do
    printf '%s\n' '#!/bin/sh' \
      "echo \"\${SHIPYARD_TEST_DEPTH-<unset>} \${SHIPYARD_FIXTURE_HONESTY-<unset>}\" > \"$d/seen/$_n\"" \
      "exit 0" > "$d/t/$_n.sh"
  done
  for _a in "$@"; do
    printf '%s\n' '#!/bin/sh' \
      "echo \"\${SHIPYARD_TEST_DEPTH-<unset>} \${SHIPYARD_FIXTURE_HONESTY-<unset>}\" > \"$d/seen/${_a%%=*}\"" \
      "echo stub says hello" "exit ${_a#*=}" > "$d/t/${_a%%=*}.sh"
  done
}
run() { RECAULK_MACOS_TIER_TESTS="$d/t" sh tests/guest/run-macos-tier.sh > "$d/out" 2>&1 && rc=0 || rc=$?; }

stubs
run
[ "$rc" = 0 ] || { bad "all exit 0 but the tier exited $rc"; cat "$d/out"; }
for n in $names; do
  grep -q "^PASS $n " "$d/out" || bad "no PASS line for $n"
  [ "$(cat "$d/seen/$n" 2>/dev/null)" = "full 1" ] \
    || bad "$n did not get SHIPYARD_TEST_DEPTH=full SHIPYARD_FIXTURE_HONESTY=1: $(cat "$d/seen/$n" 2>/dev/null)"
done

stubs "$first=77"
run
[ "$rc" != 0 ] || bad "a skipped test did not fail the tier"
grep -q "^SKIP $first " "$d/out" || bad "no SKIP line for $first"
grep -q "^PASS $last " "$d/out" || bad "the other tests were not run after a skip"
grep -q 'stub says hello' "$d/out" || bad "a skipped test's output was not shown"

stubs "$last=1"
run
[ "$rc" != 0 ] || bad "a failed test did not fail the tier"
grep -q "^FAIL $last " "$d/out" || bad "no FAIL line for $last"

stubs
rm "$d/t/$last.sh"
run
[ "$rc" = 1 ] || bad "a missing test exited $rc, not 1"
! grep -q '^PASS ' "$d/out" || bad "tests ran though one was missing"

[ "$fail" = 0 ] && echo "macos-tier-test: ok"
exit "$fail"
