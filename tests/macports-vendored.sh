#!/bin/sh
# platform: host-agnostic
set -eu
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
V=vendor/macports-legacy-support
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/macports-vendored.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT

want="$(sed -n 's/^TREE_SHA256=//p' components/macports-legacy-support/version)"
[ -n "$want" ] || bad "components/macports-legacy-support/version has no TREE_SHA256"
[ -d "$V" ] || { bad "$V does not exist"; exit 1; }
got="$(sh build/macports-tree-hash.sh "$V")"
[ "$got" = "$want" ] || bad "$V hashes to $got, TREE_SHA256 is $want"

[ -z "$(find vendor ! -type f ! -type d -print | head -1)" ] || bad "vendor/ holds a symlink or special file: $(find vendor ! -type f ! -type d -print | head -3)"
if command -v git >/dev/null 2>&1 && git rev-parse --git-dir >/dev/null 2>&1; then
  ignored="$(find vendor -print | git check-ignore --stdin | head -3 || :)"
  [ -z "$ignored" ] || bad "vendor/ holds ignored paths: $ignored"
fi

cp -R "$V" "$D/copy"
printf 'x' >> "$D/copy/src/atcalls.c"
[ "$(sh build/macports-tree-hash.sh "$D/copy")" != "$want" ] || bad "a changed byte in src/atcalls.c did not change the hash"

[ "$fail" = 0 ] && echo "macports-vendored OK"
exit $fail
