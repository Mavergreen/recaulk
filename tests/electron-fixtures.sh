#!/bin/sh
# platform: host-agnostic -- python3; no network, and no Electron
# spec: electron/tests/stage2/run_fixtures.py, electron/tests/stage2/required-slugs.json -- the fixtures' runner never
#       passes what hung, failed or said nothing, and the required slugs are the apps' and the content's
set -eu
cd "$(dirname "$0")/.."
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the fixtures' tests"; exit 1; }
python3 -B -m unittest electron/tests/stage2/test_run_fixtures.py electron/tests/stage2/test_slugs.py electron/tests/stage2/test_final_*.py electron/tests/stage2/test_verify_final.py
echo 'electron-fixtures OK'
