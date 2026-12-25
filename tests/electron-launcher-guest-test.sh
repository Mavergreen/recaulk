#!/bin/sh
# platform: host-agnostic -- builds what tests/electron-launcher-test.sh builds; runs it on the disposable 10.9 guest only (RECAULK_TEST_PHASE)
# spec: electron/tests/launcher/run.py -- the launcher from very long paths, odd bundles and hostile environments, which
#       a machine someone uses must not see: without the guest's marker it runs nothing and exits 77
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  . tests/helpers/electron-launcher-programs.sh
fi
runtime_half
/usr/bin/python electron/tests/launcher/run.py guest "$(dirname "$(tbin launcher)")"
echo "electron-launcher-guest-test OK"
