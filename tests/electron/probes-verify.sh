#!/bin/sh
# platform: host-agnostic -- python3; a fake probe stands in for wkprobe
# spec: electron/tests/probes/verify.py, run-probes.sh -- a probe that did not run never passes
set -eu
cd "$(dirname "$0")/../.."
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }
python3 -B -m unittest electron/tests/probes/test_verify.py electron/tests/probes/test_run_probes.py
echo 'probes-verify OK'
