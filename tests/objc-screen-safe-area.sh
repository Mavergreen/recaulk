#!/bin/sh
# platform: host-agnostic
# spec: README.md "Objective-C methods" -- only the selected provider adds an absent screen accessor
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  build_area() {
    name=$1
    shift
    "$CC" $FLAGS -Wall -Werror -UNDEBUG -fno-objc-arc "$@" tests/c/objc_screen_safe_area.m \
      "$T/lib/librecaulk-objc.a" -framework AppKit -o "$(tbin "$name")"
  }
  build_area unrooted -DUNROOTED
  build_area area -Wl,-u,___recaulk_objc_activate_screen_safe_area
  build_area existing -DOWN_AREA -Wl,-u,___recaulk_objc_activate_screen_safe_area
  check_loads "$(tbin unrooted)" "$(tbin area)" "$(tbin existing)"
fi
runtime_half
for name in unrooted area existing; do
  "$(tbin "$name")"
done
