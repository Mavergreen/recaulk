#!/bin/sh
# platform: host-agnostic -- reads tests/plain-tests.txt as text and runs build/run-plain-tests.sh on fake tests
# spec: README.md "Building from a clone" -- make test and make check run the tests tests/plain-tests.txt lists:
#       every listed path exists, every tests/*.sh is listed or named, with a reason, in an excluded group,
#       the kext-loading tests are never listed, and build/run-plain-tests.sh says PASS, SKIP or FAIL per test
#       and fails when one fails
set -eu
cd "$(dirname "$0")/.."
R="$PWD"
L=tests/plain-tests.txt
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/plain-tests-list.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT

[ -f "$L" ] || { echo "FAIL: no $L"; exit 1; }
# spec: tests/plain-tests.txt header -- a listed test is a line that is neither blank nor a comment
grep -v '^[[:space:]]*#' "$L" | awk 'NF { print $1 }' > "$D/listed"
[ -s "$D/listed" ] || bad "$L lists no test"
while read -r t; do
  [ -f "$t" ] || bad "$L lists $t, which does not exist"
done < "$D/listed"
dups="$(sort "$D/listed" | uniq -d)"
[ -z "$dups" ] || bad "$L lists these more than once: $dups"

# spec: tests/plain-tests.txt header -- an excluded group is a comment "# excluded (REASON): PATH..."; the reason is not empty
sed -n 's/^# excluded ([^)][^)]*): //p' "$L" | tr ' ' '\n' | awk 'NF' > "$D/excluded"
# spec: README.md "Building from a clone" -- not only the *-test.sh runtime tests: a new test of any kind is either
#       run against a plain build or excluded with its reason
for t in tests/*.sh; do
  if grep -qxF "$t" "$D/listed"; then
    ! grep -qxF "$t" "$D/excluded" || bad "$t is both listed and excluded"
  else
    grep -qxF "$t" "$D/excluded" || bad "$t is neither listed nor in an excluded group with its reason"
  fi
done
while read -r t; do
  [ -f "$t" ] || bad "an excluded group names $t, which does not exist"
done < "$D/excluded"

# spec: README.md "Building from a clone" -- the kext tests load kernel extensions; make test never runs them
for t in tests/kfix-runtime-test.sh tests/kext-runtime-test.sh; do
  ! grep -qxF "$t" "$D/listed" || bad "$L lists $t, which loads a kext"
done

# spec: README.md "Building from a clone" -- make check runs the static gates, under the "# check" heading
sed -n '/^# check$/,$p' "$L" | grep -v '^[[:space:]]*#' | awk 'NF { print $1 }' > "$D/check"
for t in tests/rule-backfills-add-only.sh tests/rule-no-duplicates.sh tests/one-backfill-per-member.sh \
    tests/headers.sh tests/declarations.sh; do
  grep -qxF "$t" "$D/check" || bad "$t is not under $L's \"# check\" heading"
done

# spec: README.md "Building from a clone" -- its variables table is the Makefile's: each variable the Makefile sets (its
#       *_ENV helpers aside) has one row, whose default is the Makefile's value ("empty" for an empty one), and no other row
sed -nE 's/^([A-Z][A-Z_]*) =( (.*))?$/\1 \3/p' Makefile | grep -v '^[A-Z_]*_ENV ' > "$D/make-vars"
[ -s "$D/make-vars" ] || bad "no variables read from the Makefile"
sed -n '/^## Building from a clone$/,/^## /p' README.md \
  | sed -nE 's/^\| `([A-Z][A-Z_]*)` \| (empty|`[^`]*`) \| .*/\1 \2/p' | sed -E 's/ empty$/ /; s/ `(.*)`$/ \1/' > "$D/readme-vars"
while read -r n v; do
  got="$(awk -v n="$n" '$1 == n { sub(/^[^ ]* ?/, ""); print; f = 1 } END { exit !f }' "$D/readme-vars")" \
    || { bad "README.md's variables table has no row for the Makefile's $n"; continue; }
  [ "$got" = "$v" ] || bad "README.md says $n defaults to '$got'; the Makefile says '$v'"
done < "$D/make-vars"
while read -r n v; do
  grep -q "^$n " "$D/make-vars" || bad "README.md's variables table has a row for $n, which the Makefile does not set"
done < "$D/readme-vars"

# spec: build/run-plain-tests.sh header -- a fake list: one test passes, one skips (77), one fails; and one under
#       "# check", which only the check section runs
F="$D/fake"
mkdir -p "$F/tests"
printf '#!/bin/sh\necho fine\n' > "$F/tests/good.sh"
printf '#!/bin/sh\necho "SKIP: not here"\nexit 77\n' > "$F/tests/skip.sh"
printf '#!/bin/sh\necho "the reason it broke"\nexit 3\n' > "$F/tests/bad.sh"
printf '#!/bin/sh\necho checked\n' > "$F/tests/static.sh"
printf '# a comment\ntests/good.sh\n\ntests/skip.sh\ntests/bad.sh\n# check\ntests/static.sh\n' > "$F/list.txt"
rc=0
(cd "$F" && sh "$R/build/run-plain-tests.sh" list.txt) > "$D/run.out" 2>&1 || rc=$?
[ "$rc" = 1 ] || bad "run-plain-tests.sh exited $rc on a list with a failing test, not 1: $(cat "$D/run.out")"
grep -q '^PASS: tests/good.sh' "$D/run.out" || bad "no PASS line for the passing test: $(cat "$D/run.out")"
grep -q '^SKIP: tests/skip.sh' "$D/run.out" || bad "no SKIP line for the exit-77 test: $(cat "$D/run.out")"
grep -q '^FAIL: tests/bad.sh' "$D/run.out" || bad "no FAIL line for the failing test: $(cat "$D/run.out")"
grep -q 'the reason it broke' "$D/run.out" || bad "the failing test's output is not shown: $(cat "$D/run.out")"
! grep -q 'static.sh' "$D/run.out" || bad "the test section ran a test under \"# check\": $(cat "$D/run.out")"
rc=0
(cd "$F" && sh "$R/build/run-plain-tests.sh" list.txt check) > "$D/check.out" 2>&1 || rc=$?
[ "$rc" = 0 ] || bad "run-plain-tests.sh exited $rc on the check section, whose one test passes: $(cat "$D/check.out")"
grep -q '^PASS: tests/static.sh' "$D/check.out" || bad "the check section did not run tests/static.sh: $(cat "$D/check.out")"
! grep -q 'good.sh' "$D/check.out" || bad "the check section ran a test above \"# check\": $(cat "$D/check.out")"
printf 'tests/missing.sh\n' > "$F/missing.txt"
rc=0
(cd "$F" && sh "$R/build/run-plain-tests.sh" missing.txt) > "$D/missing.out" 2>&1 || rc=$?
[ "$rc" = 1 ] && grep -q '^FAIL: tests/missing.sh' "$D/missing.out" \
  || bad "a listed test that does not exist is not a FAIL (rc $rc): $(cat "$D/missing.out")"
# spec: build/run-plain-tests.sh header -- a section that names no test fails, so a lost "# check" line, or one
#       with nothing under it, is not a check that passed
printf 'tests/good.sh\n' > "$F/nocheck.txt"
printf 'tests/good.sh\n# check\n# only a comment\n' > "$F/emptycheck.txt"
printf '# check\ntests/static.sh\n' > "$F/emptytest.txt"
for c in "nocheck.txt check" "emptycheck.txt check" "emptytest.txt test"; do
  rc=0
  # shellcheck disable=SC2086
  (cd "$F" && sh "$R/build/run-plain-tests.sh" $c) > "$D/empty.out" 2>&1 || rc=$?
  [ "$rc" = 1 ] && grep -q '^FAIL: ' "$D/empty.out" \
    || bad "run-plain-tests.sh $c, a section naming no test, is not a FAIL (rc $rc): $(cat "$D/empty.out")"
done

[ "$fail" = 0 ] && echo "PASS: plain-tests-list"
exit "$fail"
