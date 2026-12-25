#!/bin/sh
# platform: host-agnostic -- sourced after built.sh, in a test's build half
# spec: electron/tests/launcher/run.py -- the programs it runs, into this test's tbin: the published launcher, its test
#       build, the fakes for osascript and syslog, and one dylib per kind of runtime
S=electron/tests/launcher
sh build/build-electron-launcher.sh "$(tbin launcher)"
sh build/build-electron-launcher.sh --test-variant "$(tbin launcher-test)"
for p in dialog empty-argv spawn-osascript; do
  "$CC" $FLAGS -arch x86_64 -Wall -Werror "$S/$p.c" -o "$(tbin $p)"
done
"$CC" $FLAGS -arch x86_64 -Wall -Werror -dynamiclib "$S/stuck-syslog.c" -o "$(tbin stuck-syslog.dylib)"
for who in beside installed other; do
  "$CC" $FLAGS -arch x86_64 -Wall -Werror "-DWHO=\"$who\"" -dynamiclib "$S/runtime.c" -o "$(tbin $who.dylib)"
done
"$CC" $FLAGS -arch x86_64 -Wall -Werror -DWHO='"noentry"' -DNO_ENTRY -dynamiclib "$S/runtime.c" -o "$(tbin noentry.dylib)"
"$CC" $FLAGS -arch x86_64 -Wall -Werror -DWHO='"unbound"' -DMISSING_SYMBOL -Wl,-undefined,dynamic_lookup \
  -dynamiclib "$S/runtime.c" -o "$(tbin unbound.dylib)"
"$CC" $FLAGS -arch x86_64 -Wall -Werror -DWHO='"entry"' -Wl,-install_name,@loader_path/entry.dylib \
  -dynamiclib "$S/runtime.c" -o "$(tbin entry.dylib)"
"$CC" $FLAGS -arch x86_64 -dynamiclib "$(tbin entry.dylib)" "-Wl,-reexport_library,$(tbin entry.dylib)" -o "$(tbin reexport.dylib)"
check_loads "$(tbin launcher)" "$(tbin launcher-test)"
