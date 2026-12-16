#!/bin/sh
# platform: host-agnostic -- compare libSystem and the staged dylib on 10.9 (RECAULK_TEST_PHASE)
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
if compiling; then
  "$CC" $FLAGS -arch x86_64 -Wall -Werror tests/c/dotnet_probes.c -o "$(tbin probe)"
  check_loads "$(tbin probe)"
fi
runtime_half
"$(tbin probe)" "$T/lib/libRecaulkSystem.dylib"
