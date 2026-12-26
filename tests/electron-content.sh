#!/bin/sh
# platform: host-agnostic -- python3; no network
# spec: electron/content/grammar.md, electron/content/defaults-table.md, electron/sdk/SPI.md -- the committed content of
#       I = 1, C = 0 is canonical, is what its sources build, and agrees with the documents.
#       tests/electron/content-regenerate.sh is the half that needs the network
set -eu
cd "$(dirname "$0")/.."
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the interface content's tests"; exit 1; }
python3 -B -m unittest electron/tests/content/test_ids.py electron/tests/content/test_content.py \
  electron/tests/content/test_defaults.py electron/tests/content/test_generator.py
echo 'electron-content OK'
