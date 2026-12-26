#!/bin/sh
# platform: macOS-only -- the disposable 10.9.5 CI guest; POSIX sh and /usr/bin/python 2.7
# spec: electron/tests/probes/judge.py -- what a probes dispatch runs: guest-run.sh, and then the verdict on its whole log
#   usage: guest-lanes.sh INPUTS [NAME...]   (guest-run.sh's)
#          The verdicts are the last lines, and it exits 0 only when every selection passed. A selection that needs the fresh user runs only
#          with RECAULK_FRESH_LANE=true, which runner-fresh-user.sh sets once that user is logged in; before that this says so and exits 0.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
plan="$(shift; "${PYTHON:-/usr/bin/python}" "$HERE/selection.py" plan "$@" 2>/dev/null)" || plan=
fresh= selected=
eval "$plan"
# spec: .github/workflows/release.yml on-mavericks -- the step after this one is there exactly when the selection says fresh=true
case "$fresh:${RECAULK_FRESH_LANE:-}:$plan" in
  1:true:*|*:*:) ;;
  1:*) echo "electron guest-lanes: $selected runs as the fresh user, once the job has logged that in: nothing ran"; exit 0 ;;
  :true:*) echo "electron guest-lanes: $selected does not run as the fresh user: nothing ran"; exit 1 ;;
esac
D="$(mktemp -d "${TMPDIR:-/tmp}/guest-lanes.XXXXXX")" || { echo "electron guest-lanes: mktemp failed, so nothing ran"; exit 1; }
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
# spec: guest-run.sh restore -- tee outlives a signal, so that guest-run.sh can still say what it puts back
{ sh "$HERE/guest-run.sh" "$@" 2>&1; echo "$?" > "$D/status"; } | { trap '' HUP INT TERM; exec tee "$D/log"; }
status=0
"${PYTHON:-/usr/bin/python}" "$HERE/judge.py" "$D/log" --status "$(cat "$D/status" 2>/dev/null)" 2>&1 || status=1
exit "$status"
