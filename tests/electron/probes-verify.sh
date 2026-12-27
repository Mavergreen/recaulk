#!/bin/sh
# platform: host-agnostic -- python3; a fake probe stands in for wkprobe, and stubs for the guest's commands
# spec: electron/tests/probes/judge.py, verify.py, guest-run.sh, electron/tests/panes/verify_panes.py, electron/tests/stage2/rows.py -- a probe that did not run never passes
#   Runs the tests of electron/tests/probes, panes and stage2 in groups of ten, four groups at a time (PROBES_VERIFY_JOBS), since most of their
#   time is spent waiting; each group's output is printed whole. Arguments, if any, are the test files to run.
set -eu
cd "$(dirname "$0")/../.."
# spec: tests/electron/probes-build.sh -- both fail at once without python3: a verifier that did not run passes nothing
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the probes' tests"; exit 1; }
if [ $# -eq 0 ]; then
  set -- electron/tests/probes/test_*.py electron/tests/panes/test_*.py electron/tests/stage2/test_*.py
  # platform: a plain build has no node, and CI has
  if command -v node >/dev/null 2>&1; then node electron/tests/panes/test_overlap.js; else echo "probes-verify: no node, so test_overlap.js did not run"; fi
fi
D="$(mktemp -d "${TMPDIR:-/tmp}/probes-verify.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
# spec: electron/tests/probes/test_verify.py -- a file that does not load is a test of its own here, which fails
python3 -B - "$@" > "$D/tests" <<'PY'
import os
import sys
import unittest

sys.path.insert(0, os.getcwd())


def each(suite):
    for test in suite:
        if isinstance(test, unittest.TestSuite):
            for inner in each(test):
                yield inner
        else:
            yield test.id()


for path in sys.argv[1:]:
    name = os.path.splitext(path)[0].replace("/", ".")
    found = list(each(unittest.defaultTestLoader.loadTestsFromName(name)))
    if not found or [one for one in found if one.startswith("unittest.")]:
        found = [name]
    print("\n".join(found))
PY
count="$(wc -l < "$D/tests" | tr -d ' ')"
[ "$count" -gt 0 ] || { echo "FAIL: no tests of the probes found"; exit 1; }
status=0
# shellcheck disable=SC2016  # the inner sh expands these
xargs -n 10 -P "${PROBES_VERIFY_JOBS:-4}" sh -c '
  log="$0/$$.log" status=0
  python3 -B -m unittest "$@" > "$log" 2>&1 || status=1
  cat "$log"
  exit $status' "$D" < "$D/tests" || status=1
ran="$(sed -n 's/^Ran \([0-9]*\) tests* in .*/\1/p' "$D"/*.log | awk '{ n += $1 } END { print n + 0 }')"
[ "$ran" = "$count" ] || { echo "FAIL: $ran of $count tests ran"; status=1; }
[ "$status" = 0 ] || { echo "probes-verify FAILED"; exit 1; }
echo "probes-verify OK: $count tests"
