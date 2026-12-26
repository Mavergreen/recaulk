#!/bin/sh
# platform: host-agnostic -- python3 and the host's own C compiler
# spec: electron/runtime-support/provisional/schemalib.py -- what this branch proposes to Drydock: the checker of its schemas.
#       PROVISIONAL until Drydock agrees, so passing is no conformance
set -eu
cd "$(dirname "$0")/../.."
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the provisional schemas' tests"; exit 1; }
python3 -B -m unittest electron/tests/provisional/test_schemalib.py
echo 'electron/provisional OK (PROVISIONAL: Drydock has not agreed these schemas)'
