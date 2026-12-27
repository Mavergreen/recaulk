#!/bin/sh
# platform: macOS-only -- disposable guest, with guest-baseline.sh's marker and opt-in
# spec: probes/verify.py judge_webkit1 -- one untraced pass of the dual host on WebKit1.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
[ "$#" = 1 ] || exit 2
limit=1500
status=0
BASELINE_BUDGET=$limit "${PYTHON:-/usr/bin/python}" "$HERE/bound.py" "$limit" \
  sh "$HERE/guest-baseline.sh" webkit1-suites "$1" || status=$?
if [ "$status" = 124 ]; then echo "webkit1-suites: INCOMPLETE exceeded $limit seconds"; fi
echo "ELECTRON-PROBE {\"mode\":\"webkit1-done\",\"exit\":$status}"
exit "$status"
