#!/bin/sh
# platform: host-agnostic -- links AppKit consumers of librecaulk-objc.a with clang22; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "Objective-C methods" -- NSView's willOpenMenu:withEvent: and didCloseMenu:withEvent: (10.11) are
#       no-ops behind ___recaulk_objc_activate_view_menu, so an override's super call returns; unrooted, 10.9 lacks
#       them, and a group finding any member already there adds none of its members.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
A="$T/lib/librecaulk-objc.a"
ROOT=-Wl,-u,___recaulk_objc_activate_view_menu
if compiling; then
  [ -f "$A" ] || { echo "FAIL: the stage has no lib/librecaulk-objc.a"; exit 1; }
  "$CC" $FLAGS -fno-objc-arc -Wall -Werror -c tests/c/objc_view_menu_events.m -o "$(tbin menu.o)"
  "$CC" $FLAGS -fno-objc-arc -Wall -Werror -DRECAULK_OWN_WILL_OPEN_MENU -c tests/c/objc_view_menu_events.m \
    -o "$(tbin own.o)"
  "$CC" $FLAGS "$(tbin menu.o)" "$A" -framework AppKit -o "$(tbin unrooted)"
  "$CC" $FLAGS "$(tbin menu.o)" "$A" $ROOT -framework AppKit -o "$(tbin rooted)"
  "$CC" $FLAGS "$(tbin own.o)" "$A" $ROOT -framework AppKit -o "$(tbin own)"
  check_loads "$(tbin unrooted)" "$(tbin rooted)" "$(tbin own)"
fi
runtime_half
"$(tbin unrooted)" unrooted
"$(tbin rooted)" rooted
"$(tbin own)" own
echo "objc-view-menu-events OK"
