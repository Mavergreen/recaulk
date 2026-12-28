#!/bin/sh
# platform: host-agnostic. Compile the loader with test content and a file for the dialog.
# spec: tests/electron/core-build.sh and build/electron-final-app.sh
# Usage: sh build/electron-test-loader.sh SCRATCH OUTPUT
set -eu
cd "$(dirname "$0")/.."
D=$1
T=electron/tests/loader
C=electron/runtime/content
B="$(sh build/fetch-clang22.sh)/bin"
. build/msc.sh
SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
L=electron/runtime/loader
R=electron/runtime-support/webkit-order
X=electron/content/schemas
link() { "$B/clang" --no-default-config --target=x86_64-apple-macos10.9 -isysroot "$SDK" -std=c11 -O1 -g -fvisibility=hidden \
  "-I$C" "-I$L" "-I$R" -fuse-ld=lld "--ld-path=$B/ld64.lld" "$@"; }
python3 -B "$C/embed-names.py" "$X/hfs-names.json" "$C/nfc-names.json" "$D/names.c"
python3 -B "$C/embed-schema.py" "$D/schema.c" "receipt=$X/receipt-schema.json" "requirements=$X/requirements-schema.json" \
  "vocabulary=$X/vocabulary-schema.json" "observation=$X/observation-schema.json"
link -dynamiclib '-DEH_BUILD="20261226.1"' -DEH_LOADER_TEST "-I$T" "$C"/*.c "$D/test/content.c" "$D/names.c" "$D/schema.c" "$T/dialog.c" \
  "$L/EHObserve.c" "$L/EHRefusal.c" "$L/EHImage.c" "$L/EHNodeFacts.c" "$L/loader.c" "$R/webkit_order.c" -framework CoreFoundation \
  -o "$2"
