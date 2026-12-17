#!/bin/sh
# platform: host-agnostic -- compiles x86_64 consumers and runs them on Mavericks (RECAULK_TEST_PHASE)
# spec: README.md "Objective-C methods" -- the bitmap port and constructor roots are independent
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  build_port() {
    name=$1 root=$2
    shift 2
    "$CC" $FLAGS -Wall -Werror -UNDEBUG -fno-objc-arc "$@" tests/c/objc_graphics_port.m \
      -Wl,-u,___recaulk_objc_activate_"$root" "$T/lib/librecaulk-objc.a" -framework AppKit -o "$(tbin "$name")"
  }
  build_port constructor graphics_context
  build_port port graphics_port
  build_port existing graphics_port -DOWN_PORT
  check_loads "$(tbin constructor)" "$(tbin port)" "$(tbin existing)"
fi
runtime_half
for name in constructor port existing; do
  "$(tbin "$name")" "$name"
done
