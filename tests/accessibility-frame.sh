#!/bin/sh
# platform: host-agnostic -- checks static and dylib clients on Mavericks (RECAULK_TEST_PHASE)
# spec: README.md "AppKit data" -- convert a view rectangle into accessibility screen coordinates
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  compile_frame() {
    "$CC" $FLAGS -fobjc-arc -UNDEBUG -Wall -Werror -isystem "$T/include/recaulk" \
      tests/c/accessibility_frame.m -framework AppKit -framework CoreGraphics "$@"
  }
  compile_frame "$T/lib/librecaulk-objc.a" -o "$(tbin static)"
  compile_frame -L"$T/lib" -L"$T/lib/stand-in" -lRecaulkObjC -Wl,-rpath,"$T/lib" $DYLIB_RPATH -o "$(tbin dylib)"
  check_loads "$(tbin static)" "$(tbin dylib)"
fi
runtime_half
"$(tbin static)"
DYLD_LIBRARY_PATH="$T/lib" "$(tbin dylib)"
