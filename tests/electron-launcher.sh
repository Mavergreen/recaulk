#!/bin/sh
# platform: host-agnostic -- builds the launcher with clang22 on any host and reads it; runs nothing it builds
# spec: electron/launcher/README.md -- the bytes the interface artifact publishes: the same from any checkout, work
#       directory and environment; x86_64 for 10.9, unsigned, on libSystem alone; and exactly the load commands,
#       undefined symbols and strings reviewed in electron/launcher/*.txt, so no override can hide in them
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/.."
. build/msc.sh
S=electron/launcher
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/electron-launcher.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
CL="$(sh build/fetch-clang22.sh)"
PY="$(command -v python3 || echo /usr/bin/python)"

sh build/build-electron-launcher.sh "$D/one"
L="$D/one"

# spec: build/build-electron-launcher.sh -- a second build from another checkout path, work directory and environment
R="$D/another checkout/deeper"
mkdir -p "$R/electron" "$R/components" "$D/other tmp"
cp -R build "$R/build"
cp -R "$S" "$R/electron/launcher"
cp -R components/clang22 "$R/components/clang22"
(
  TMPDIR="$D/other tmp" CPATH=/nonexistent CFLAGS=-DDIALOG_PROGRAM=1 SOURCE_DATE_EPOCH=1 MACOSX_DEPLOYMENT_TARGET=10.12
  CCC_OVERRIDE_OPTIONS='# +-DRECAULK_LAUNCHER_TEST' RECAULK_LAUNCHER_TEST=1 LDFLAGS=-Wl,-no_pie ZERO_AR_DATE=1
  export TMPDIR CPATH CFLAGS SOURCE_DATE_EPOCH MACOSX_DEPLOYMENT_TARGET CCC_OVERRIDE_OPTIONS RECAULK_LAUNCHER_TEST LDFLAGS ZERO_AR_DATE
  cd /
  sh "$R/build/build-electron-launcher.sh" "$D/two"
) || bad "the second build failed"
cmp "$L" "$D/two" || bad "two builds from different places differ"
for p in "$PWD" "$D" "${TMPDIR:-/tmp}" "$CL" .sdk launcher.c; do
  ! grep -qF -- "$p" "$L" || bad "the launcher holds a build path: $p"
done

[ "$("$CL/bin/llvm-lipo" -info "$L" | sed 's/.*: //; s/ *$//')" = x86_64 ] || bad "not a thin x86_64 Mach-O"
"$CL/bin/llvm-otool" -hv "$L" | tail -n 1 | grep -q ' EXECUTE .* PIE$' || bad "not a position-independent executable"
"$CL/bin/llvm-otool" -l "$L" > "$D/load"
exactly() {
  diff -u "$S/$1" "$D/$1" || bad "$2; if the change is meant, review it and record it in $S/$1"
}
awk '$1 == "cmd" { print $2 }' "$D/load" > "$D/load-commands.txt"
exactly load-commands.txt "the load commands are not the reviewed ones"
awk '$1 == "cmd" { v = ($2 == "LC_VERSION_MIN_MACOSX") } v && ($1 == "version" || $1 == "sdk") { print $1, $2 }' "$D/load" > "$D/version"
[ "$(cat "$D/version")" = "version 10.9
sdk 10.9" ] || bad "it is not for 10.9 with the 10.9 SDK: $(cat "$D/version")"
[ "$(awk '$1 == "cmd" { d = ($2 ~ /DYLIB/) } d && $1 == "name" { print $2 }' "$D/load")" = /usr/lib/libSystem.B.dylib ] ||
  bad "it links more than libSystem"
"$CL/bin/llvm-nm" -u --just-symbol-name "$L" | sort > "$D/undefined-symbols.txt"
exactly undefined-symbols.txt "the undefined symbols are not the reviewed ones"
[ "$("$CL/bin/llvm-nm" --defined-only --just-symbol-name "$L" | sort | xargs)" = '__mh_execute_header _main' ] ||
  bad "it defines more than main: a back-fill or a local symbol came in"

# spec: electron/launcher/README.md "Signing" -- 16 bytes is LC_CODE_SIGNATURE's size
used="$("$CL/bin/llvm-otool" -h "$L" | tail -n 1 | awk '{ print 32 + $7 }')"
text="$(awk '$1 == "sectname" { t = ($2 == "__text") } t && $1 == "offset" { print $2 }' "$D/load")"
[ $((text - used)) -ge 1024 ] || bad "only $((text - used)) bytes for a signer's load command"

# spec: electron/launcher/README.md "Tests" -- the test build's settings are in the test build and not in this one
"$PY" electron/tests/launcher/read_strings.py "$L" | sort > "$D/strings.txt" || bad "its strings could not be read"
sort "$S/strings.txt" > "$D/want-strings"
diff -u "$D/want-strings" "$D/strings.txt" || bad "the strings are not the reviewed ones; if the change is meant, review it and record it in $S/strings.txt"
sh build/build-electron-launcher.sh --test-variant "$D/test"
"$PY" electron/tests/launcher/read_strings.py "$D/test" | sort > "$D/test-strings"
[ "$(comm -13 "$D/strings.txt" "$D/test-strings" | xargs)" = './dialog ./installed/runtime.dylib' ] ||
  bad "the test build differs from the published one in more than its two paths: $(comm -3 "$D/strings.txt" "$D/test-strings")"
[ "$(grep -c RECAULK_LAUNCHER_TEST "$S/launcher.c")" = 2 ] && [ "$(grep -c '^#if' "$S/launcher.c")" = 1 ] ||
  bad "launcher.c has another conditional than the one block of settings"

[ "$fail" = 0 ] && echo "electron-launcher OK: SHA-256 $("$PY" -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$L")"
exit "$fail"
