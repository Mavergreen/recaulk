#!/bin/sh
# platform: host-agnostic -- links AppKit consumers of librecaulk-objc.a with clang22; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "Objective-C methods" -- -[NSControl lineBreakMode] and its setter (10.10) are its cell's, behind the
#       AppKit root ___recaulk_objc_activate; a control with no cell reads NSLineBreakByWordWrapping; unrooted, NSControl
#       lacks them.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
A="$T/lib/librecaulk-objc.a"
if compiling; then
  [ -f "$A" ] || { echo "FAIL: the stage has no lib/librecaulk-objc.a"; exit 1; }
  "$NM" -g "$A" > "$(tbin objc.nm)" || { echo "FAIL: $NM -g could not read librecaulk-objc.a"; exit 1; }
  for sym in ___recaulk_objc_control_line_break_mode ___recaulk_objc_control_set_line_break_mode; do
    grep -q " T $sym\$" "$(tbin objc.nm)" || { echo "FAIL: librecaulk-objc.a does not define $sym"; exit 1; }
  done
  "$CC" $FLAGS -fno-objc-arc -Wall -Werror -c tests/c/objc_control_line_break.m -o "$(tbin line-break.o)"
  "$CC" $FLAGS "$(tbin line-break.o)" "$A" -framework AppKit -framework Carbon -o "$(tbin unrooted)"
  "$CC" $FLAGS "$(tbin line-break.o)" "$A" -Wl,-u,___recaulk_objc_activate -framework AppKit -framework Carbon \
    -o "$(tbin rooted)"
  check_loads "$(tbin unrooted)" "$(tbin rooted)"
fi
runtime_half
"$(tbin unrooted)" unrooted
"$(tbin rooted)" rooted
echo "objc-control-line-break OK"
