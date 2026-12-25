#!/bin/sh
# platform: host-agnostic -- python3; a fake probe stands in for wkprobe, and stubs for the guest's commands
# spec: electron/tests/probes/verify.py, run-probes.sh, guest-run.sh, electron/tests/panes/verify_panes.py, run_panes.py -- a probe that did not run never passes
set -eu
cd "$(dirname "$0")/../.."
# spec: tests/electron/probes-build.sh -- both fail at once without python3: a verifier that did not run passes nothing
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the probes' tests"; exit 1; }
python3 -B -m unittest electron/tests/probes/test_verify.py electron/tests/probes/test_run_probes.py \
  electron/tests/probes/test_guest_run.py electron/tests/probes/test_guest_baseline.py
for t in verify_panes run_panes pixels; do python3 -B "electron/tests/panes/test_$t.py"; done
echo 'probes-verify OK'
