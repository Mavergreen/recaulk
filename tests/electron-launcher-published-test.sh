#!/bin/sh
# platform: host-agnostic -- builds what tests/electron-launcher-test.sh builds; runs on 10.9 (RECAULK_TEST_PHASE), before the pkg is installed (RECAULK_BEFORE_INSTALL)
# spec: electron/tests/launcher/run.py -- the published launcher itself, which looks at the real installed path first. With
#       a runtime there the guest fails this, and a developer's machine skips it with 77
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  . tests/helpers/electron-launcher-programs.sh
fi
runtime_half
/usr/bin/python electron/tests/launcher/run.py published "$(dirname "$(tbin launcher)")"
echo "electron-launcher-published-test OK"
