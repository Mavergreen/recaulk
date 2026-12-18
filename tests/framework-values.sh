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
  # spec: README.md "Framework strings" -- selecting one marker must leave its sibling out.
  "$CC" $FLAGS -arch x86_64 -Wall -Werror -isystem "$T/include/recaulk" \
    -x objective-c - -x none "$T/lib/librecaulk.a" -framework CoreFoundation -lobjc -o "$(tbin one)" <<'EOF'
#import <AppKit/AppKit.h>
int main(void) { return !CFEqual((CFStringRef)NSTextListMarkerDisc, CFSTR("{disc}")); }
EOF
  "$NM" -gU "$(tbin one)" > "$(tbin names)"
  grep -q ' _NSTextListMarkerDisc$' "$(tbin names)"
  if grep -q ' _NSTextListMarkerDecimal$' "$(tbin names)"; then exit 1; fi
  check_loads "$(tbin one)" "$(tbin static)" "$(tbin dylib)"
fi
runtime_half
"$(tbin one)"
"$(tbin static)"
DYLD_LIBRARY_PATH="$T/lib" "$(tbin dylib)"
