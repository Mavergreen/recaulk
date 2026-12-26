#!/bin/sh
# platform: host-agnostic -- node; without one this fails, since a codec nothing ran is not shown unchanged
# spec: electron/tests/js/codec-test.js -- one codec per side, with electron/upstream's bytes and results; clone-test.js,
#       structured clone as text, which stage 2 puts under both sides; load-test.js, what settles loadURL's promise;
#       documents-test.js, what else crosses fd 3. At the top of tests/, not under tests/electron-runtime.sh: make check runs that, and a plain build has no node
set -eu
cd "$(dirname "$0")/.."
command -v node >/dev/null 2>&1 || { echo "FAIL: no node to run the codec tests"; exit 1; }
node electron/tests/js/codec-test.js
node electron/tests/js/clone-test.js
node electron/tests/js/load-test.js
node electron/tests/js/documents-test.js
echo 'electron-codec OK'
