#!/bin/sh
# platform: host-agnostic -- builds an x86_64 program from src/kpatch/park.c; runs it on 10.9 (RECAULK_TEST_PHASE)
# spec: docs/kernel-patch-library.md -- the write: every CPU there or nothing written, all sites or none, and no CPU left
#       waiting whatever the answer
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror -DKP_HOST tests/c/kpatch_park.c src/kpatch/park.c -o "$(tbin park)"
  check_loads "$(tbin park)"
fi
runtime_half
"$(tbin park)"
