#!/bin/sh
# platform: host-agnostic
# spec: tests/plain-tests-list.sh -- the tests of electron/runtime, each in tests/electron/. They run from this one file
#       at the top of tests/ because run-repo-tests.sh runs only that level. A test that does not exit 0 fails, so none
#       of them skips.
set -eu
cd "$(dirname "$0")/.."
fail=0
run() { sh "tests/electron/$1.sh" || { echo "FAIL: tests/electron/$1.sh"; fail=1; }; }

run runtime-copy
run trace-compare
run seams
run engine-cases

[ "$fail" = 0 ] && echo "electron-runtime OK"
exit $fail
