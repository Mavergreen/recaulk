#!/bin/sh
# platform: host-agnostic -- python3, node and openssl; no network, and no Electron
# spec: electron/tests/stage2/test_flows.py -- each fixture's flow runs to its end on a stand-in for Electron
set -eu
cd "$(dirname "$0")/.."
for t in python3 node openssl; do
  command -v "$t" >/dev/null 2>&1 || { echo "FAIL: no $t to run the fixtures' flows"; exit 1; }
done
python3 -B -m unittest electron/tests/stage2/test_flows.py
echo 'electron-fixture-flows OK'
