#!/bin/sh
# platform: macOS-only -- fresh Aqua session of a disposable guest
# spec: probes/selection.py FINAL and probes/guest-run.sh, after the fresh-user and network checks
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
limit=4500
python="${PYTHON:-/usr/bin/python}"
status=0
"$python" "$HERE/../baseline/bound.py" "$limit" "$python" -B "$HERE/run_final.py" || status=$?
if [ "$status" = 124 ]; then echo "stage2-final: INCOMPLETE exceeded $limit seconds"; fi
if [ "$status" = 0 ]; then echo 'STAGE2-FINAL completed 1/1 true|'; fi
exit "$status"
