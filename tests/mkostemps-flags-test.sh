#!/bin/sh
# platform: host-agnostic -- builds an x86_64 program against the staged headers and librecaulk.a; runs it on 10.9 (RECAULK_TEST_PHASE)
# spec: build/macports-superseded.txt "mktemp.o" -- Recaulk's mkostemp and mkostemps return an O_RDWR descriptor on
#       every path, hold O_SHLOCK or O_EXLOCK on it when they return, keep O_CLOEXEC on the lock path and honour
#       O_APPEND, as 10.12's do; MacPorts 1.6.0's reopens O_RDONLY to lock
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  "$CC" $FLAGS -arch x86_64 -Wall -Werror -isystem "$T/include/recaulk" \
    tests/c/mkostemps_flags.c "$T/lib/librecaulk.a" -o "$(tbin static)"
  "$CC" $FLAGS -arch x86_64 -Wall -Werror -isystem "$T/include/recaulk" \
    tests/c/mkostemps_flags.c -L"$T/lib" -lRecaulkSystem $DYLIB_RPATH -o "$(tbin dylib)"
  check_loads "$(tbin static)" "$(tbin dylib)"
fi
runtime_half
"$(tbin static)"
DYLD_LIBRARY_PATH="$T/lib" "$(tbin dylib)"
