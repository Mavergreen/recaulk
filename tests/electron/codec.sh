#!/bin/sh
# platform: host-agnostic -- node; without one this fails, since a codec nothing ran is not shown unchanged
# spec: electron/tests/js/codec-test.js -- one codec per side, with electron/upstream's bytes and results
set -eu
cd "$(dirname "$0")/../.."
command -v node >/dev/null 2>&1 || { echo "FAIL: no node to run the codec tests"; exit 1; }
node electron/tests/js/codec-test.js
echo 'codec OK'
