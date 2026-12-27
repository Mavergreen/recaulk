#!/bin/sh
# platform: host-agnostic -- builds an x86_64 program from src/kpatch/rules.c; runs it on 10.9 (RECAULK_TEST_PHASE)
# spec: docs/kernel-patch-library.md -- the kernel patch library's pure parts: the live kernel header's data section,
#       and what kp_resolve answers when a name, or the kernel file, is missing
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror tests/c/kpatch_rules.c src/kpatch/rules.c src/kext/core.c -o "$(tbin rules)"
  check_loads "$(tbin rules)"
fi
runtime_half
"$(tbin rules)"
