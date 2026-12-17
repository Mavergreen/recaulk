#!/bin/sh
# platform: host-agnostic -- links AppKit clients and runs them on Mavericks (RECAULK_TEST_PHASE)
# spec: README.md "Objective-C methods" -- constructor groups keep existing methods intact
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  compile_factories() {
    "$CC" $FLAGS -fno-objc-arc -Wall -Werror -UNDEBUG tests/c/objc_factories.m \
      -framework AppKit -framework CoreGraphics "$@"
  }
  compile_factories "$T/lib/librecaulk-objc.a" -o "$(tbin static)"
  compile_factories -DEXISTING "$T/lib/librecaulk-objc.a" -o "$(tbin existing)"
  compile_factories -L"$T/lib" -L"$T/lib/stand-in" -lRecaulkObjC -Wl,-rpath,"$T/lib" $DYLIB_RPATH -o "$(tbin dylib)"
  check_loads "$(tbin static)" "$(tbin existing)" "$(tbin dylib)"
fi
runtime_half
"$(tbin existing)"
"$(tbin static)"
DYLD_LIBRARY_PATH="$T/lib" "$(tbin dylib)"
