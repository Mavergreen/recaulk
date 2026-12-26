#!/bin/sh
# platform: host-agnostic
# spec: electron/tests/node-probes/guest-node.sh -- fetches on the runner what the probes of Node in the app install in the guest
#   usage: sh build/fetch-electron-node-inputs.sh OUTDIR
#          OUTDIR/nodejs-<tag>.pkg      the node24 that components/node24/version pins, which the probes are built against
#          OUTDIR/libcxx22-<tag>.pkg    its C++ library, from the clang-22 release that components/clang22/version pins
#          OUTDIR/openssl35-<tag>.pkg   the oldest openssl35 that this node24 installs with, which its manifest names
#          Each is verified against its release's SHA256SUMS. OUTDIR must hold no other release of them.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
case "$#:${1:-}" in 1:[!-]*) ;; *) echo "usage: sh build/fetch-electron-node-inputs.sh OUTDIR" >&2; exit 2 ;; esac
. "$ROOT/build/msc.sh"
fetch() { sh "$SHIPYARD_SCRIPTS/fetch-release-pkg.sh" "$1" "$3" "$2-$3.pkg" "$OUT"; }
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/node-inputs.XXXXXX")"
trap 'rm -rf "${tmp:?}"' EXIT
trap 'exit 1' HUP INT TERM
node="$(cat "$ROOT/components/node24/version")"
fetch nodejs-24 nodejs "$node"
fetch clang-22 libcxx22 "$(cat "$ROOT/components/clang22/version")"
sh "$SHIPYARD_SCRIPTS/pkg_read.sh" expand "$OUT/nodejs-$node.pkg" "$tmp/pkg"
sh "$SHIPYARD_SCRIPTS/pkg_read.sh" payload "$tmp/pkg" dev.mavergreen.nodejs.node24 "$tmp/payload" '*/node24/mavergreen.plist'
# platform: its preinstall refuses an older one, 2026-12-25: 24.24.0-mavericks.15 needs 3.5.10-mavericks.25, and the baseline's
#           pins have .15
openssl="$(python3 -I -c 'import plistlib, sys
with open(sys.argv[1], "rb") as f:
    needs = dict(one.partition(">=")[::2] for one in plistlib.load(f)["requires"])
print(needs["openssl35"])' "$tmp/payload/usr/local/mavergreen/node24/mavergreen.plist")"
[ -n "$openssl" ] || { echo "fetch-electron-node-inputs: node24 $node names no least openssl35" >&2; exit 1; }
fetch openssl-35 openssl35 "$openssl"
