#!/bin/sh
# platform: host-agnostic -- builds the launcher, its test build and fake runtimes; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: electron/launcher/README.md -- what the frozen launcher does in every case the file lists
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
S=electron/tests/launcher
if compiling; then
  sh build/build-electron-launcher.sh "$(tbin launcher)"
  sh build/build-electron-launcher.sh --test-variant "$(tbin launcher-test)"
  for p in dialog empty-argv; do
    "$CC" $FLAGS -arch x86_64 -Wall -Werror "$S/$p.c" -o "$(tbin $p)"
  done
  for who in beside installed other; do
    "$CC" $FLAGS -arch x86_64 -Wall -Werror "-DWHO=\"$who\"" -dynamiclib "$S/runtime.c" -o "$(tbin $who.dylib)"
  done
  "$CC" $FLAGS -arch x86_64 -Wall -Werror -DWHO='"noentry"' -DNO_ENTRY -dynamiclib "$S/runtime.c" -o "$(tbin noentry.dylib)"
  "$CC" $FLAGS -arch x86_64 -Wall -Werror -DWHO='"unbound"' -DMISSING_SYMBOL -Wl,-undefined,dynamic_lookup \
    -dynamiclib "$S/runtime.c" -o "$(tbin unbound.dylib)"
  check_loads "$(tbin launcher)" "$(tbin launcher-test)"
fi
runtime_half
/usr/bin/python "$S/run.py" "$(dirname "$(tbin launcher)")"
echo "electron-launcher-test OK"
