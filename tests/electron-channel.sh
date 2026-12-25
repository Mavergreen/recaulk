#!/bin/sh
# platform: host-agnostic -- node; without one this fails, since a channel nothing ran is not shown to keep its order
# spec: electron/tests/js/channel-test.js -- NativeChannel, made from the native binding, is today's Channel to its
#       callers. At the top of tests/, not under tests/electron-runtime.sh, for the reason tests/electron-codec.sh gives
set -eu
cd "$(dirname "$0")/.."
command -v node >/dev/null 2>&1 || { echo "FAIL: no node to run the channel tests"; exit 1; }
node electron/tests/js/channel-test.js
echo 'electron-channel OK'
