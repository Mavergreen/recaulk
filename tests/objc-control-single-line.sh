#!/bin/sh
# platform: host-agnostic -- links AppKit consumers of librecaulk-objc.a with clang22; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "Objective-C methods" -- -[NSControl usesSingleLineMode] and its setter (10.10) are its cell's, behind
#       the AppKit root ___recaulk_objc_activate; unrooted, NSControl lacks them.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
A="$T/lib/librecaulk-objc.a"
if compiling; then
  [ -f "$A" ] || { echo "FAIL: the stage has no lib/librecaulk-objc.a"; exit 1; }
  "$CC" $FLAGS -fno-objc-arc -Wall -Werror -c tests/c/objc_control_single_line.m -o "$(tbin single-line.o)"
  "$CC" $FLAGS "$(tbin single-line.o)" "$A" -framework AppKit -framework Carbon -o "$(tbin unrooted)"
  "$CC" $FLAGS "$(tbin single-line.o)" "$A" -Wl,-u,___recaulk_objc_activate -framework AppKit -framework Carbon \
    -o "$(tbin rooted)"
  "$CC" $FLAGS "$(tbin single-line.o)" "$A" -Wl,-u,___recaulk_objc_activate_control -framework AppKit \
    -o "$(tbin control)"
  "$NM" "$(tbin control)" > "$(tbin control.nm)"
  if grep -q ' ___recaulk_objc_activate$' "$(tbin control.nm)"; then
    echo "FAIL: control-only link pulled in the full AppKit root"
    exit 1
  fi
  check_loads "$(tbin unrooted)" "$(tbin rooted)" "$(tbin control)"
fi
runtime_half
"$(tbin unrooted)" unrooted
"$(tbin rooted)" rooted
"$(tbin control)" rooted
echo "objc-control-single-line OK"
