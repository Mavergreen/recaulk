#!/bin/sh
# platform: host-agnostic -- builds the staged static archive and dylib's x86_64 programs; runs them on 10.9 (RECAULK_TEST_PHASE)
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  "$CC" $FLAGS -arch x86_64 -Wall -Werror -UNDEBUG -isystem "$T/include/recaulk" \
    tests/c/framework_values.m "$T/lib/librecaulk.a" -framework CoreVideo -framework CoreFoundation -lobjc -o "$(tbin static)"
  "$CC" $FLAGS -arch x86_64 -Wall -Werror -UNDEBUG -isystem "$T/include/recaulk" \
    -x objective-c++ tests/c/framework_values.m -L"$T/lib" -lRecaulkSystem $DYLIB_RPATH -framework CoreVideo -framework CoreFoundation -lobjc -o "$(tbin dylib)"
  check_loads "$(tbin static)" "$(tbin dylib)"
fi
runtime_half
"$(tbin static)"
DYLD_LIBRARY_PATH="$T/lib" "$(tbin dylib)"
