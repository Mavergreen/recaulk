#!/bin/sh
# platform: host-agnostic -- python3 and grep; no network
# spec: electron/content/grammar.md "The schemas" -- the schemas of the receipt, an observation, requirements.json and
#       vocabulary.json, and the reference reader: each field and each rule can refuse, and honest documents are read. The
#       runtime's own reader names only fields that they have; tests/electron/accept-c.sh runs it
set -eu
cd "$(dirname "$0")/.."
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the schemas' tests"; exit 1; }
python3 -B -m unittest electron/tests/content/test_schemalib.py electron/tests/content/test_receipt.py \
  electron/tests/content/test_node_and_vocabulary.py electron/tests/content/test_node_exports.py \
  electron/tests/content/test_c_names.py
echo 'electron-receipt OK'
