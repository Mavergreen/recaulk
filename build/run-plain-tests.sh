#!/bin/sh
# platform: host-agnostic -- POSIX sh, 10.9's /bin/sh included; needs no shipyard
#   usage: sh build/run-plain-tests.sh LIST [test|check]
#          Runs each test LIST names, from the current directory, one after another: the tests above LIST's
#          "# check" line (test, the default) or those below it (check). Prints PASS, SKIP (exit 77) or FAIL per
#          test, a failing test's output after its FAIL line, and exits 1 if any test failed or the section
#          names no test.
# spec: README.md "Building from a clone" -- make test and make check run this; the release's CI runs the whole
#       suite through shipyard's run-repo-tests.sh instead
set -eu
list="${1:?usage: run-plain-tests.sh LIST [test|check]}"
section="${2:-test}"
case "$section" in test|check) ;; *) echo "run-plain-tests: section '$section': want test or check" >&2; exit 2 ;; esac
[ -f "$list" ] || { echo "run-plain-tests: no $list" >&2; exit 2; }
# platform: make passes its command-line variables to a test's own make through MAKEFLAGS; a test starts from
#           the environment make test gave it, not from this make's
unset MAKEFLAGS MFLAGS MAKELEVEL MAKEOVERRIDES

D="$(mktemp -d "${TMPDIR:-/tmp}/run-plain-tests.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
log="$D/log"
pass=0; skip=0; failed=0
if [ "$section" = check ]; then sed -n '/^# check$/,$p' "$list"; else sed '/^# check$/,$d' "$list"; fi \
  | grep -v '^[[:space:]]*#' | awk 'NF { print $1 }' > "$D/tests" || :
if [ ! -s "$D/tests" ]; then
  echo "FAIL: $list names no test in its $section section"
  echo "run-plain-tests ($section): 0 passed, 0 skipped, 1 failed"
  exit 1
fi
while read -r t; do
  if [ ! -f "$t" ]; then
    echo "FAIL: $t (no such test)"; failed=$((failed + 1)); continue
  fi
  rc=0
  sh "$t" > "$log" 2>&1 < /dev/null || rc=$?
  case "$rc" in
    0) echo "PASS: $t"; pass=$((pass + 1)) ;;
    77) echo "SKIP: $t -- $(awk 'NF { l = $0 } END { print l }' "$log")"; skip=$((skip + 1)) ;;
    *) echo "FAIL: $t (exit $rc)"; sed 's/^/    /' "$log"; failed=$((failed + 1)) ;;
  esac
done < "$D/tests"
echo "run-plain-tests ($section): $pass passed, $skip skipped, $failed failed"
[ "$failed" = 0 ]
