#!/bin/sh
# platform: host-agnostic -- build the clients here and run them in the Mavericks guest (RECAULK_TEST_PHASE)
# spec: README.md "Objective-C methods" -- opt-in HSB factory and existing implementation
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  build_hsb() {
    name=$1
    shift
    "$CC" $FLAGS -Wall -Werror -UNDEBUG -fno-objc-arc tests/c/objc_color_hsb.m "$@" \
      "$T/lib/librecaulk-objc.a" -framework AppKit -o "$(tbin "$name")"
  }
  build_hsb absent -Wl,-u,___recaulk_objc_activate_color_indigo
  build_hsb factory -Wl,-u,___recaulk_objc_activate_color_hsb
  build_hsb existing -DOWN_HSB -Wl,-u,___recaulk_objc_activate_color_hsb
  check_loads "$(tbin absent)" "$(tbin factory)" "$(tbin existing)"
fi
runtime_half
for name in absent factory existing; do
  "$(tbin "$name")" "$name"
done
