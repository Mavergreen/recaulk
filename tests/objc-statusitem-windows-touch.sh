#!/bin/sh
# platform: host-agnostic -- links AppKit consumers of librecaulk-objc.a with clang22; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "Objective-C methods" -- -[NSStatusItem button] (the item itself, which answers setToolTip:, setImage:
#       and the rest on 10.9), -[NSApplication enumerateWindowsWithOptions:usingBlock:] (over -windows, or for
#       NSWindowListOrderedFrontToBack over the window server's front-to-back list, panels included, never
#       -orderedWindows; the window server is stubbed, as a shell outside the login session cannot reach it)
#       and -[NSTouch type] (NSTouchTypeIndirect), each behind its own root; unrooted, 10.9 lacks all three.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
A="$T/lib/librecaulk-objc.a"
ROOTS="-Wl,-u,___recaulk_objc_activate_status_item -Wl,-u,___recaulk_objc_activate_application_windows -Wl,-u,___recaulk_objc_activate_touch"
if compiling; then
  [ -f "$A" ] || { echo "FAIL: the stage has no lib/librecaulk-objc.a"; exit 1; }
  "$CC" $FLAGS -fno-objc-arc -fblocks -Wall -Werror -c tests/c/objc_statusitem_windows_touch.m -o "$(tbin swt.o)"
  "$CC" $FLAGS "$(tbin swt.o)" "$A" -framework AppKit -o "$(tbin unrooted)"
  # shellcheck disable=SC2086
  "$CC" $FLAGS "$(tbin swt.o)" "$A" $ROOTS -framework AppKit -o "$(tbin rooted)"
  check_loads "$(tbin unrooted)" "$(tbin rooted)"
fi
runtime_half
"$(tbin unrooted)" unrooted
"$(tbin rooted)" rooted
echo "objc-statusitem-windows-touch OK"
