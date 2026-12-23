#!/bin/sh
# platform: host-agnostic
set -eu
cd "$(dirname "$0")/.."
V=electron/upstream
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/electron-vendored.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT

want="$(sed -n 's/^TREE_SHA256=//p' components/electron-converter/version)"
[ -n "$want" ] || bad "components/electron-converter/version has no TREE_SHA256"
[ -d "$V" ] || { bad "$V does not exist"; exit 1; }
got="$(sh build/vendored-tree-hash.sh "$V")"
[ "$got" = "$want" ] || bad "$V hashes to $got, TREE_SHA256 is $want: refresh it only with sh build/update-electron-converter.sh"
[ -z "$(find "$V" ! -type f ! -type d -print | head -1)" ] || bad "$V holds a symlink or special file"

cp -R "$V" "$D/copy"
printf 'x' >> "$D/copy/LICENSE"
[ "$(sh build/vendored-tree-hash.sh "$D/copy")" != "$want" ] || bad "a changed byte in LICENSE did not change the hash"

[ "$fail" = 0 ] && echo "electron-vendored OK"
exit $fail
