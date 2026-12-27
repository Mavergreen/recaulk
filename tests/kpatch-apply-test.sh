#!/bin/sh
# platform: host-agnostic -- builds an x86_64 program from src/kpatch/apply.c; runs it on 10.9 (RECAULK_TEST_PHASE)
# spec: docs/kernel-patch-library.md -- applying and restoring a plan: what is refused changes nothing and leaves nothing
#       behind, and a restore that is refused can be tried again; a hook's handler goes live with its bytes, and its kext may
#       leave only when no thread is in it
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror -DKP_HOST tests/c/kpatch_apply.c src/kpatch/apply.c src/kpatch/park.c \
    src/kpatch/rules.c src/kpatch/stub.c src/kext/core.c -o "$(tbin apply)"
  check_loads "$(tbin apply)"
fi
runtime_half
"$(tbin apply)"
