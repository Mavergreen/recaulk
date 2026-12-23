#!/bin/sh
# platform: host-agnostic
set -eu
SELF="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SELF/.." && pwd)"
[ $# -eq 0 ] || { echo "usage: sh build/update-electron-converter.sh -- fetches Electron-Converter's DIGEST from REPO, replaces electron/upstream whole with Recaulk's retained paths of that commit and writes TREE_SHA256 into components/electron-converter/version. Needs git and the network: a maintainer runs it" >&2; exit 2; }
PINFILE="$ROOT/components/electron-converter/version"
pin() { sed -n "s/^$1=//p" "$PINFILE"; }
repo="$(pin REPO)"
digest="$(pin DIGEST)"
[ -n "$repo" ] && [ -n "$digest" ] || { echo "update-electron-converter: $PINFILE needs REPO and DIGEST" >&2; exit 1; }
DEST="$ROOT/electron/upstream"
T="$(mktemp -d "$ROOT/electron/.update-electron-converter.XXXXXX")"
trap 'rm -rf "${T:?}"' EXIT
cd "$ROOT"
git cat-file -e "$digest^{commit}" 2>/dev/null || git fetch -q "$repo" "$digest"
[ "$(git rev-parse "$digest^{commit}")" = "$digest" ] || { echo "update-electron-converter: $repo did not give commit $digest" >&2; exit 1; }
# spec: PROVENANCE.md "Electron-Converter reference": Drydock owns bin/, src/ and tools/, Recaulk the rest
mkdir "$T/src"
git -c tar.umask=0022 archive --format=tar "$digest" -- .gitignore LICENSE README.md docs runtime tests | tar -xf - -C "$T/src"
if [ -n "$(find "$T/src" ! -type f ! -type d -print | head -1)" ]; then
  echo "update-electron-converter: the commit holds a symlink or special file; the vendored tree is regular files only" >&2; exit 1
fi
tree="$(sh "$SELF/vendored-tree-hash.sh" "$T/src")"
if [ -e "$DEST" ]; then mv "$DEST" "$T/old"; fi
mv "$T/src" "$DEST"
awk -v v="$tree" 'index($0, "TREE_SHA256=") == 1 { $0 = "TREE_SHA256=" v; seen = 1 } { print } END { if (!seen) print "TREE_SHA256=" v }' "$PINFILE" > "$T/version"
cat "$T/version" > "$PINFILE"
echo "update-electron-converter: electron/upstream at $digest, TREE_SHA256=$tree" >&2
