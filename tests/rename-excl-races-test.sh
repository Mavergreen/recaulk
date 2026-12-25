#!/bin/sh
# platform: host-agnostic -- builds an x86_64 program against the staged archive's at-calls; runs it on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "Renaming without replacing" -- src/backfills/rename_excl.h compiled into the test with hooks
#       around fstatat, linkat and unlinkat, which make each race happen at the step it names
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror -isystem "$T/include/recaulk" \
    tests/c/rename_excl_races.c "$T/lib/librecaulk.a" $ARCHIVE_LIBS -o "$(tbin races)"
  check_loads "$(tbin races)"
fi
runtime_half
"$(tbin races)"
