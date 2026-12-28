#!/bin/sh
# platform: macOS-only -- the disposable 10.9.5 CI guest, in the job's prepare, before the login that restarts it
# spec: electron/tests/probes/selection.py node -- the half of node that needs nobody logged in
#   usage: guest-prepare.sh
#          Runs node/guest-node.sh before-login when node is selected, and keeps its output in NODE_PREPARE_LOG, on disk, which
#          the restart leaves alone. guest-run.sh prints that log before the other half, for the verifier. It always exits 0:
#          a failure in prepare would stop the job before anything ran, and the verdict is the verifier's.
set -u
say() { echo "electron guest-prepare: $*"; }
HERE="$(cd "$(dirname "$0")" && pwd)"
PYTHON="${PYTHON:-/usr/bin/python}"
KEPT="${NODE_PREPARE_LOG:-/private/var/tmp/recaulk-electron-node-before-login.log}"
# spec: electron/tests/probes/test_selection.py -- the same two keys as guest-run.sh's
[ -x "${GUEST_MARKER:-/usr/local/sbin/guest-macosx-shutdown}" ] || { say "not a disposable mavericks-vm guest, so nothing ran"; exit 0; }
[ "${RECAULK_ELECTRON_PROBES:-}" = true ] || { say "no probes run asked for this, so nothing ran"; exit 0; }
exec 2>&1
plan="$("$PYTHON" "$HERE/selection.py" plan)" || { say "the selection cannot run, so nothing ran"; exit 0; }
eval "$plan"
[ -n "$node" ] || { say "node is not selected, so nothing ran"; exit 0; }
# platform: a failed redirection of : ends dash and ksh, so it has its own shell
( : > "$KEPT" ) 2>/dev/null || { say "could not write $KEPT, so nothing ran"; exit 0; }
status=0
"$PYTHON" "$HERE/baseline/bound.py" "${NODE_PREPARE_BOUND:-600}" sh "$HERE/node/guest-node.sh" before-login >> "$KEPT" 2>&1 || status=$?
say "guest-node.sh before-login exited $status" >> "$KEPT"
cat "$KEPT"
exit 0
