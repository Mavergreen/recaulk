#!/bin/sh
# platform: host-agnostic -- builds the launcher, its test build and fake runtimes; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: electron/launcher/README.md -- what the frozen launcher does in every case the file lists, but for the launches
#       only a disposable guest should see (tests/electron-launcher-guest-test.sh)
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  . tests/helpers/electron-launcher-programs.sh
fi
runtime_half
/usr/bin/python electron/tests/launcher/run.py here "$(dirname "$(tbin launcher)")"
echo "electron-launcher-test OK"
