#!/bin/sh
# platform: host-agnostic -- python3; made-up logs, no probe
# spec: electron/tests/node-probes/verify.py -- each rule for run A has a log that must not pass. At the top of tests/,
#       because run-repo-tests.sh runs only that level
set -eu
cd "$(dirname "$0")/.."
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the verifier's tests"; exit 1; }
python3 -B electron/tests/node-probes/test_verify.py
echo 'electron-node-probes OK'
