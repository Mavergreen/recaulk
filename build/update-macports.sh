#!/bin/sh
# platform: host-agnostic
set -eu
SELF="$(cd "$(dirname "$0")" && pwd)"
. "$SELF/lib.sh"
[ $# -eq 0 ] || { echo "usage: sh build/update-macports.sh -- fetches MacPorts legacy-support at REPO/DIGEST (verified against TARBALL_SHA256), replaces vendor/macports-legacy-support whole and writes TREE_SHA256 into components/macports-legacy-support/version. The only networked step: a maintainer or pins-bot runs it" >&2; exit 2; }
repo="$(macports_pin REPO)"
digest="$(macports_pin DIGEST)"
sha="$(macports_pin TARBALL_SHA256)"
PINFILE="$MAVERICKS_ROOT/components/macports-legacy-support/version"
VENDOR="$MAVERICKS_ROOT/vendor"
DEST="$VENDOR/macports-legacy-support"
mkdir -p "$VENDOR"
T="$(mktemp -d "$VENDOR/.update-macports.XXXXXX")"
trap 'rm -rf "${T:?}"' EXIT
sh "$SHIPYARD_SCRIPTS/fetch_pinned_source.sh" "$repo" "$digest" "$sha" "$T/src" 1>&2 \
  || { echo "update-macports: the MacPorts source did not verify -- if the MacPorts pin moved, run sh build/pin-source-tarball.sh first" >&2; exit 1; }
# platform: fetch_pinned_source.sh adds this provenance file; the vendored tree is the tarball's files and nothing else
rm -f "$T/src/.mavergreen-source"
# platform: the tarball's five symlinks (manual_tests/*.h, *.cpp and test/test_stat.c_link) point at sibling test
#           files; the plain-file vendor tree has none, and the library build (make slib) reads src/ and include/ only
find "$T/src" -type l -exec rm -f {} +
if [ -n "$(find "$T/src" ! -type f ! -type d -print | head -1)" ]; then
  echo "update-macports: the tarball holds a special file; the vendored tree is regular files only" >&2; exit 1
fi
tree="$(sh "$SELF/macports-tree-hash.sh" "$T/src")"
# platform: staged beside DEST, then renamed in, so a failure leaves the old tree
if [ -e "$DEST" ]; then mv "$DEST" "$T/old"; fi
mv "$T/src" "$DEST"
awk -v v="$tree" 'index($0, "TREE_SHA256=") == 1 { $0 = "TREE_SHA256=" v; seen = 1 } { print } END { if (!seen) print "TREE_SHA256=" v }' "$PINFILE" > "$T/version"
cat "$T/version" > "$PINFILE"
echo "update-macports: vendor/macports-legacy-support at $digest, TREE_SHA256=$tree" >&2
