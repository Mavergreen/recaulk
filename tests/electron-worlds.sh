#!/bin/sh
# platform: host-agnostic -- node; without one this fails, since scripts that nothing ran are not shown to be safe
# spec: electron/tests/js/worlds-test.js -- the scripts of the page's, the preload's and our own world. At the top of
#       tests/, not under tests/electron-runtime.sh: make check runs that, and a plain build has no node
set -eu
cd "$(dirname "$0")/.."
command -v node >/dev/null 2>&1 || { echo "FAIL: no node to run the worlds' tests"; exit 1; }
node electron/tests/js/worlds-test.js
echo 'electron-worlds OK'
